import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart' as device;
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1_transport.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/plugins/plugin_ble_session.dart';
import 'package:reaprime/src/services/ble/universal_ble_transport.dart';
import 'package:universal_ble/universal_ble.dart';

const _serviceUuid = '0000a000-0000-1000-8000-00805f9b34fb';
const _charUuid = '0000a00e-0000-1000-8000-00805f9b34fb';
const _writeTimeout = Duration(milliseconds: 50);

class _FakeBlePlatform extends UniversalBlePlatform {
  BleConnectionState connectionStateResult = BleConnectionState.connected;
  Completer<BleConnectionState>? connectionStateBlocker;
  bool emitDisconnectEvent = true;
  int ignoredDisconnects = 0;
  bool hangWrites = false;
  Completer<void>? writeBlocker;
  Completer<void>? notifiableBlocker;
  UniversalBleException? writeError;
  int connectCalls = 0;
  int writeCalls = 0;
  int getConnectionStateCalls = 0;
  int clearGattCacheCalls = 0;
  int discoverServicesCalls = 0;
  int stopScanCalls = 0;
  bool scanning = false;
  bool updateConnectionStateOnLifecycle = false;
  Completer<void>? clearGattCacheBlocker;
  Completer<void>? serviceDiscoveryBlocker;
  BleDevice? scanResult;
  final List<Object> serviceDiscoveryResults = [];
  final List<String> disconnectCalls = [];
  Completer<void>? disconnectRequested;
  final List<BleInputProperty> notificationProperties = [];
  final List<BleOutputProperty> writeProperties = [];
  final List<Uint8List> writeValues = [];
  final Set<BleOutputProperty> unsupportedWriteProperties = {};

  bool throwOnSecondSetNotifiable = false;
  final Map<String, int> _setNotifiableCounts = {};

  @override
  Future<AvailabilityState> getBluetoothAvailabilityState() async =>
      AvailabilityState.poweredOn;

  @override
  Future<bool> enableBluetooth() async => true;

  @override
  Future<bool> disableBluetooth() async => false;

  @override
  Future<void> startScan({
    ScanFilter? scanFilter,
    PlatformConfig? platformConfig,
  }) async {
    scanning = true;
    final result = scanResult;
    if (result != null) updateScanResult(result);
  }

  @override
  Future<void> stopScan() async {
    stopScanCalls++;
    scanning = false;
  }

  @override
  Future<bool> isScanning() async => scanning;

  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    ConnectionPlatformConfig? platformConfig,
  }) async {
    connectCalls++;
    if (updateConnectionStateOnLifecycle) {
      connectionStateResult = BleConnectionState.connected;
    }
    updateConnection(deviceId, true);
  }

  @override
  Future<void> disconnect(String deviceId) async {
    disconnectCalls.add(deviceId);
    if (disconnectRequested?.isCompleted == false) {
      disconnectRequested!.complete();
    }
    if (ignoredDisconnects > 0) {
      ignoredDisconnects--;
      return;
    }
    connectionStateResult = BleConnectionState.disconnected;
    if (emitDisconnectEvent) updateConnection(deviceId, false);
  }

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors,
  ) async {
    discoverServicesCalls++;
    await serviceDiscoveryBlocker?.future;
    if (serviceDiscoveryResults.isEmpty) return [];
    final result = serviceDiscoveryResults.removeAt(0);
    if (result is Error || result is Exception) throw result;
    return result as List<BleService>;
  }

  @override
  Future<void> clearGattCache(String deviceId) async {
    clearGattCacheCalls++;
    await clearGattCacheBlocker?.future;
  }

  @override
  Future<void> setNotifiable(
    String deviceId,
    String service,
    String characteristic,
    BleInputProperty bleInputProperty,
  ) async {
    notificationProperties.add(bleInputProperty);
    final key = '$deviceId/$characteristic';
    final count = (_setNotifiableCounts[key] ?? 0) + 1;
    _setNotifiableCounts[key] = count;
    final blocker = notifiableBlocker;
    if (count == 2 && blocker != null) {
      await blocker.future;
    }
    if (throwOnSecondSetNotifiable && count == 2) {
      throw UniversalBleException(
        code: UniversalBleErrorCode.failed,
        message: 'simulated CCCD write failure',
      );
    }
  }

  @override
  Future<Uint8List> readValue(
    String deviceId,
    String service,
    String characteristic, {
    Duration? timeout,
  }) async => Uint8List(0);

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {
    writeCalls++;
    writeProperties.add(bleOutputProperty);
    writeValues.add(Uint8List.fromList(value));
    if (unsupportedWriteProperties.contains(bleOutputProperty)) {
      throw UniversalBleException(
        code: bleOutputProperty == BleOutputProperty.withoutResponse
            ? UniversalBleErrorCode
                  .characteristicDoesNotSupportWriteWithoutResponse
            : UniversalBleErrorCode.characteristicDoesNotSupportWrite,
        message: 'Characteristic does not support $bleOutputProperty',
      );
    }
    if (writeError case final error?) throw error;
    if (hangWrites) {
      await (writeBlocker ?? Completer<void>()).future;
    }
  }

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async => 23;

  @override
  Future<int> readRssi(String deviceId) async => -50;

  @override
  Future<void> requestConnectionPriority(
    String deviceId,
    BleConnectionPriority priority,
  ) async {}

  @override
  Future<bool> isPaired(String deviceId) async => false;

  @override
  Future<bool> pair(String deviceId) async => true;

  @override
  Future<void> unpair(String deviceId) async {}

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async {
    getConnectionStateCalls++;
    return connectionStateBlocker?.future ?? connectionStateResult;
  }

  @override
  Future<List<BleDevice>> getSystemDevices(List<String>? withServices) async =>
      [];
}

void main() {
  late _FakeBlePlatform platform;
  late UniversalBleTransport transport;
  late List<device.ConnectionState> observedStates;
  late StreamSubscription<device.ConnectionState> stateSub;
  var deviceCounter = 0;
  late String deviceId;

  BleDevice bleDevice(String id, {String name = 'DE1'}) =>
      BleDevice(deviceId: id, name: name);

  Future<void> pump([int ms = 50]) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  setUp(() async {
    platform = _FakeBlePlatform();
    UniversalBle.setInstance(platform);
    UniversalBle.clearQueue();
    UniversalBle.queueType = QueueType.perDevice;
    deviceId = 'AA:BB:CC:DD:EE:${(deviceCounter++).toString().padLeft(2, '0')}';
    transport = UniversalBleTransport(
      device: bleDevice(deviceId),
      // Platform-neutral: the generic recovery tests must not depend on the
      // CI runner's OS (Linux would add real BlueZ settle/connect delays).
      isAndroidOverride: false,
      isLinuxOverride: false,
      faultRecoveryGrace: const Duration(milliseconds: 200),
      faultRecoveryDisconnectTimeout: const Duration(milliseconds: 20),
    );
    observedStates = [];
    stateSub = transport.connectionState.listen(observedStates.add);
    await transport.connect();
    await pump(10);
    expect(observedStates, contains(device.ConnectionState.connected));
  });

  tearDown(() async {
    await stateSub.cancel();
    await transport.dispose();
    UniversalBle.clearQueue();
    UniversalBle.queueType = QueueType.global;
  });

  Future<void> timedOutWrite() async {
    await expectLater(
      transport.write(
        _serviceUuid,
        _charUuid,
        Uint8List.fromList([1]),
        timeout: _writeTimeout,
      ),
      throwsA(isA<TimeoutException>()),
    );
  }

  test('confirmed disconnect retains ownership until a native event', () async {
    platform.emitDisconnectEvent = false;
    platform.disconnectRequested = Completer<void>();
    var completed = false;
    final disconnect = transport.disconnectConfirmed().then(
      (_) => completed = true,
    );
    await platform.disconnectRequested!.future;
    expect(completed, isFalse);
    platform.connectionStateResult = BleConnectionState.disconnected;
    platform.updateConnection(deviceId, false);
    await disconnect;
    expect(completed, isTrue);
  });

  test(
    'confirmed disconnect accepts a disconnected native link without an event',
    () async {
      platform.emitDisconnectEvent = false;
      platform.connectionStateResult = BleConnectionState.disconnected;
      await transport.disconnectConfirmed();
      expect(
        await transport.connectionState.first,
        device.ConnectionState.disconnected,
      );
    },
  );

  test(
    'unsubscribe removes forwarding and disables native notification',
    () async {
      final received = <int>[];
      await transport.subscribe(
        _serviceUuid,
        _charUuid,
        (bytes) => received.add(bytes.first),
      );
      await transport.unsubscribe(_serviceUuid, _charUuid);
      platform.updateCharacteristicValue(
        deviceId,
        _charUuid,
        Uint8List.fromList([1]),
        null,
      );
      await Future<void>.delayed(Duration.zero);
      expect(received, isEmpty);
      expect(platform.notificationProperties.last, BleInputProperty.disabled);
    },
  );

  group('write property negotiation', () {
    test(
      'a supported write is issued once with the requested property',
      () async {
        await transport.write(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList([0x03, 0x0a]),
          withResponse: false,
        );
        await transport.write(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList([0x03, 0x0a]),
        );

        expect(platform.writeProperties, [
          BleOutputProperty.withoutResponse,
          BleOutputProperty.withResponse,
        ]);
        expect(platform.writeCalls, 2);
      },
    );

    test('write without response falls back to write with response', () async {
      platform.unsupportedWriteProperties.add(
        BleOutputProperty.withoutResponse,
      );

      await transport.write(
        _serviceUuid,
        _charUuid,
        Uint8List.fromList([0x54, 0x01, 0x01]),
        withResponse: false,
      );

      expect(platform.writeProperties, [
        BleOutputProperty.withoutResponse,
        BleOutputProperty.withResponse,
      ]);
    });

    test('a rejected write with response is never downgraded', () async {
      platform.unsupportedWriteProperties.add(BleOutputProperty.withResponse);

      await expectLater(
        transport.write(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList([0x54, 0x01, 0x01]),
        ),
        throwsA(isA<UniversalBleException>()),
      );

      expect(platform.writeProperties, [BleOutputProperty.withResponse]);
    });

    test(
      'a characteristic supporting neither write type still throws',
      () async {
        platform.unsupportedWriteProperties.addAll(BleOutputProperty.values);

        await expectLater(
          transport.write(
            _serviceUuid,
            _charUuid,
            Uint8List.fromList([0x54, 0x01, 0x01]),
            withResponse: false,
          ),
          throwsA(isA<UniversalBleException>()),
        );
        expect(platform.writeProperties.length, 2);
      },
    );
  });

  group('guarded acknowledged write', () {
    Future<Object?> startGuarded(
      List<int> bytes, {
      required void Function() beforeDispatch,
    }) => transport
        .writeGuarded(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList(bytes),
          timeout: const Duration(seconds: 5),
          beforeDispatch: beforeDispatch,
        )
        .then<Object?>((_) => null, onError: (Object error) => error);

    test('held native write: queued guarded write cancelled at dispatch sends nothing', () async {
      platform.hangWrites = true;
      platform.writeBlocker = Completer<void>();
      final active = transport.write(
        _serviceUuid,
        _charUuid,
        Uint8List.fromList([0x01]),
        timeout: const Duration(seconds: 5),
      );
      await pumpEventQueue();
      expect(platform.writeCalls, 1);

      var cancelled = false;
      final queued = startGuarded(
        [0x17],
        beforeDispatch: () {
          if (cancelled) throw StateError('cancelled at dispatch');
        },
      );
      await pumpEventQueue();
      expect(platform.writeCalls, 1);

      cancelled = true;
      platform.hangWrites = false;
      platform.writeBlocker!.complete();
      await active;

      expect(
        await queued,
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'cancelled at dispatch',
        ),
        reason: 'GUARDED_DISPATCH_CANCELS_BEFORE_NATIVE_WRITE',
      );
      expect(
        platform.writeCalls,
        1,
        reason: 'GUARDED_DISPATCH_CANCELS_BEFORE_NATIVE_WRITE',
      );
      expect(platform.writeValues, [
        [0x01],
      ]);

      await transport.write(
        _serviceUuid,
        _charUuid,
        Uint8List.fromList([0x02]),
        timeout: const Duration(seconds: 5),
      );
      expect(
        platform.writeCalls,
        2,
        reason: 'ORDINARY_WRITE_UNCHANGED_AFTER_GUARDED_CANCEL',
      );
      expect(platform.writeValues.last, [0x02]);
      expect(platform.writeProperties.last, BleOutputProperty.withResponse);
      expect(
        UniversalBle.getQueueDiagnostics(deviceId).state,
        QueueDiagnosticsState.running,
      );
      expect(
        observedStates,
        isNot(contains(device.ConnectionState.disconnected)),
      );
    });

    test(
      'guarded write requires exact connected state before dispatch',
      () async {
        final offline = UniversalBleTransport(
          device: bleDevice('FF:EE:DD:CC:BB:99'),
          isAndroidOverride: false,
          isLinuxOverride: false,
        );
        addTearDown(offline.dispose);
        final callsBefore = platform.writeCalls;
        var callbackRan = false;
        final outcome = await offline
            .writeGuarded(
              _serviceUuid,
              _charUuid,
              Uint8List.fromList([0x17]),
              timeout: const Duration(seconds: 5),
              beforeDispatch: () {
                callbackRan = true;
              },
            )
            .then<Object?>((_) => null, onError: (Object error) => error);
        expect(
          outcome,
          isA<BleGuardedWriteCancelledException>(),
          reason: 'BLE_GUARD_REQUIRES_EXACT_CONNECTED',
        );
        expect(
          callbackRan,
          isFalse,
          reason: 'BLE_GUARD_REQUIRES_EXACT_CONNECTED_SKIPS_CALLBACK',
        );
        expect(
          platform.writeCalls,
          callsBefore,
          reason: 'BLE_GUARD_REQUIRES_EXACT_CONNECTED_ZERO_WRITE',
        );
      },
    );

    test('generation replacement rejects queued guarded write at dispatch; fresh control dispatches once', () async {
      platform.hangWrites = true;
      platform.writeBlocker = Completer<void>();
      final active = transport.write(
        _serviceUuid,
        _charUuid,
        Uint8List.fromList([0x01]),
        timeout: const Duration(seconds: 5),
      );
      await pumpEventQueue();
      expect(platform.writeCalls, 1);

      var staleCallbackRan = false;
      final queued = startGuarded(
        [0x17],
        beforeDispatch: () {
          staleCallbackRan = true;
        },
      );
      await pumpEventQueue();

      await transport.connect();
      await pump(10);

      platform.hangWrites = false;
      platform.writeBlocker!.complete();
      await active;

      expect(
        await queued,
        isA<BleGuardedWriteCancelledException>(),
        reason: 'STALE_GENERATION_GUARDED_WRITE_ZERO_NATIVE_WRITES',
      );
      expect(
        platform.writeCalls,
        1,
        reason: 'STALE_GENERATION_GUARDED_WRITE_ZERO_NATIVE_WRITES',
      );
      expect(
        staleCallbackRan,
        isFalse,
        reason: 'STALE_GENERATION_GUARDED_WRITE_SKIPS_DEVICE_CALLBACK',
      );

      var controlCallbackRan = false;
      expect(
        await startGuarded(
          [0x18],
          beforeDispatch: () {
            controlCallbackRan = true;
          },
        ),
        isNull,
        reason: 'ADJACENT_VALID_GUARDED_CONTROL_SINGLE_NATIVE_WRITE',
      );
      expect(controlCallbackRan, isTrue);
      expect(
        platform.writeCalls,
        2,
        reason: 'ADJACENT_VALID_GUARDED_CONTROL_SINGLE_NATIVE_WRITE',
      );
      expect(platform.writeValues.last, [0x18]);
    });

    test('unconfirmed disconnect hold: queued guarded write never dispatches after teardown; fresh control works', () async {
      platform.emitDisconnectEvent = false;
      final probe = Completer<BleConnectionState>();
      platform.connectionStateBlocker = probe;
      platform.updateConnection(deviceId, false);
      await pumpEventQueue();
      expect(platform.getConnectionStateCalls, greaterThan(0));

      var callbackRan = false;
      final queued = startGuarded(
        [0x17],
        beforeDispatch: () {
          callbackRan = true;
        },
      );
      await pumpEventQueue();
      expect(platform.writeCalls, 0);

      await transport.connect();
      await pump(10);
      probe.complete(BleConnectionState.connected);
      await pumpEventQueue();

      expect(
        await queued,
        isA<BleGuardedWriteCancelledException>(),
        reason: 'HELD_EMPTY_QUEUE_GUARDED_WRITE_ZERO_NATIVE_WRITES',
      );
      expect(
        platform.writeCalls,
        0,
        reason: 'HELD_EMPTY_QUEUE_GUARDED_WRITE_ZERO_NATIVE_WRITES',
      );
      expect(
        callbackRan,
        isFalse,
        reason: 'HELD_EMPTY_QUEUE_GUARDED_WRITE_SKIPS_DEVICE_CALLBACK',
      );

      platform.connectionStateBlocker = null;
      expect(observedStates.last, device.ConnectionState.connected);

      var controlCallbackRan = false;
      expect(
        await startGuarded(
          [0x18],
          beforeDispatch: () {
            controlCallbackRan = true;
          },
        ),
        isNull,
        reason: 'HELD_EMPTY_QUEUE_FRESH_CONTROL_SINGLE_NATIVE_WRITE',
      );
      expect(controlCallbackRan, isTrue);
      expect(
        platform.writeCalls,
        1,
        reason: 'HELD_EMPTY_QUEUE_FRESH_CONTROL_SINGLE_NATIVE_WRITE',
      );
      expect(platform.writeValues.single, [0x18]);
    });

    test(
      'stale guarded write completion does not drain replacement queue',
      () async {
        platform.hangWrites = true;
        platform.writeBlocker = Completer<void>();
        var firstCallbackRan = false;
        final first = startGuarded(
          [0x17],
          beforeDispatch: () {
            firstCallbackRan = true;
          },
        );
        await pumpEventQueue();
        expect(firstCallbackRan, isTrue);
        expect(platform.writeCalls, 1);

        await transport.connect();
        await pump(10);

        var controlCallbackRan = false;
        final control = startGuarded(
          [0x18],
          beforeDispatch: () {
            controlCallbackRan = true;
          },
        );
        await pumpEventQueue();
        expect(
          platform.writeCalls,
          1,
          reason: 'STALE_GUARDED_ERROR_DOES_NOT_DRAIN_REPLACEMENT_QUEUE',
        );

        platform.hangWrites = false;
        platform.writeBlocker!.complete();
        expect(
          await first,
          isA<BleGuardedWriteCancelledException>(),
          reason: 'STALE_GUARDED_COMPLETION_REJECTS_OLD_ACK',
        );
        expect(
          await control,
          isNull,
          reason: 'STALE_GUARDED_ERROR_DOES_NOT_DRAIN_REPLACEMENT_QUEUE',
        );
        expect(controlCallbackRan, isTrue);
        expect(
          platform.writeCalls,
          2,
          reason: 'STALE_GUARDED_ERROR_DOES_NOT_DRAIN_REPLACEMENT_QUEUE',
        );
        expect(platform.writeValues.last, [0x18]);
        expect(
          UniversalBle.getQueueDiagnostics(deviceId).state,
          QueueDiagnosticsState.running,
        );
      },
    );

    test(
      'UnifiedDe1Transport beforeDispatch executes in native queue dispatch',
      () async {
        final unified = UnifiedDe1Transport(transport: transport);
        platform.hangWrites = true;
        platform.writeBlocker = Completer<void>();
        final active = unified.writeWithResponse(
          Endpoint.requestedState,
          Uint8List.fromList([0x02]),
          retryOnTimeout: false,
        );
        await pumpEventQueue();
        expect(platform.writeCalls, 1);

        var cancelled = false;
        final queued = unified
            .writeWithResponse(
              Endpoint.requestedState,
              Uint8List.fromList([0x17]),
              retryOnTimeout: false,
              beforeDispatch: () {
                if (cancelled) throw StateError('unified cancelled');
              },
            )
            .then<Object?>((_) => null, onError: (Object error) => error);
        await pumpEventQueue();
        expect(platform.writeCalls, 1);

        cancelled = true;
        platform.hangWrites = false;
        platform.writeBlocker!.complete();
        await active;

        expect(
          await queued,
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unified cancelled',
          ),
          reason: 'UNIFIED_GUARDED_DISPATCH_CANCELS_BEFORE_NATIVE_WRITE',
        );
        expect(
          platform.writeCalls,
          1,
          reason: 'UNIFIED_GUARDED_DISPATCH_CANCELS_BEFORE_NATIVE_WRITE',
        );

        await unified.writeWithResponse(
          Endpoint.requestedState,
          Uint8List.fromList([0x03]),
          retryOnTimeout: false,
        );
        expect(
          platform.writeCalls,
          2,
          reason: 'UNIFIED_ORDINARY_WRITE_UNCHANGED_AFTER_GUARDED_CANCEL',
        );
        expect(platform.writeValues.last, [0x03]);
      },
    );
  });

  group('GATT timeout link verification (fix 1)', () {
    test(
      'write timeout with OS reporting disconnected → emits disconnected',
      () async {
        platform.hangWrites = true;
        platform.connectionStateResult = BleConnectionState.disconnected;

        await timedOutWrite();
        await pump();

        expect(observedStates, contains(device.ConnectionState.disconnected));
      },
    );

    test(
      'write timeout with OS reporting connected → stays connected',
      () async {
        platform.hangWrites = true;
        platform.connectionStateResult = BleConnectionState.connected;

        await timedOutWrite();
        await pump();

        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
          reason:
              'a single timeout on a live link must stay fail-fast only '
              '(profile-upload safety)',
        );
        expect(
          platform.getConnectionStateCalls,
          greaterThan(0),
          reason: 'the timeout should have probed the OS link state',
        );
      },
    );

    test('unresolved native write past grace period forces teardown', () async {
      platform.hangWrites = true;
      platform.connectionStateResult = BleConnectionState.connected;

      await timedOutWrite();
      await pump(250);

      expect(observedStates, contains(device.ConnectionState.disconnected));
      expect(
        platform.disconnectCalls,
        contains(deviceId),
        reason: 'forced teardown must release the OS-level handle',
      );
    });

    test(
      'failed recovery disconnect is retried until the link drops',
      () async {
        platform.hangWrites = true;
        platform.ignoredDisconnects = 1;

        await timedOutWrite();
        await pump(300);
        expect(platform.disconnectCalls, hasLength(1));
        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
        );

        await pump(500);
        expect(platform.disconnectCalls, hasLength(2));
        expect(observedStates, contains(device.ConnectionState.disconnected));
        expect(
          UniversalBle.getQueueDiagnostics(deviceId).state,
          isNot(QueueDiagnosticsState.faulted),
        );
      },
    );

    test('recovery disconnects are not retried after disposal', () async {
      platform.hangWrites = true;
      platform.emitDisconnectEvent = false;

      await timedOutWrite();
      await pump(300);
      await transport.dispose();
      final calls = platform.disconnectCalls.length;
      await pump(900);

      expect(platform.disconnectCalls, hasLength(calls));
    });

    test(
      'timed-out link probe leaves scanning and later probes usable',
      () async {
        final probe = Completer<BleConnectionState>();
        platform.connectionStateBlocker = probe;
        await expectLater(
          transport.getConnectionState(),
          throwsA(isA<TimeoutException>()),
        );
        platform.connectionStateBlocker = null;

        await UniversalBle.startScan();
        await UniversalBle.stopScan();
        expect(
          await transport.getConnectionState(),
          device.ConnectionState.connected,
        );
        expect(
          UniversalBle.getQueueDiagnostics('global').state,
          isNot(QueueDiagnosticsState.faulted),
        );
        probe.complete(BleConnectionState.connected);
      },
    );

    test('failed disconnect leaves unresolved queue faulted', () async {
      platform.hangWrites = true;
      platform.emitDisconnectEvent = false;

      await timedOutWrite();
      await pump(300);

      expect(platform.disconnectCalls, contains(deviceId));
      expect(
        UniversalBle.getQueueDiagnostics(deviceId).state,
        QueueDiagnosticsState.faulted,
      );
      expect(
        observedStates,
        isNot(contains(device.ConnectionState.disconnected)),
      );
    });

    test(
      'late native completion clears the faulted queue without disconnecting',
      () async {
        platform.hangWrites = true;
        platform.writeBlocker = Completer<void>();
        platform.connectionStateResult = BleConnectionState.connected;

        await timedOutWrite();
        platform.writeBlocker!.complete();
        await pump(100);

        platform.hangWrites = false;
        await transport.write(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList([2]),
          timeout: _writeTimeout,
        );

        expect(platform.writeCalls, 2);
        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
        );
      },
    );
  });

  group('queue reset error handling', () {
    test(
      'post-timeout write is not dispatched while native write is unresolved',
      () async {
        platform.hangWrites = true;

        await timedOutWrite();
        await expectLater(
          transport.write(
            _serviceUuid,
            _charUuid,
            Uint8List.fromList([2]),
            timeout: _writeTimeout,
          ),
          throwsA(
            isA<UniversalBleException>().having(
              (e) => e.code,
              'code',
              UniversalBleErrorCode.operationCancelled,
            ),
          ),
        );
        await pump(100);

        expect(platform.writeCalls, 1);
      },
    );

    test(
      'faulted queue cancels pending writes without disconnecting',
      () async {
        platform.hangWrites = true;

        final active = expectLater(
          transport.write(
            _serviceUuid,
            _charUuid,
            Uint8List.fromList([1]),
            timeout: _writeTimeout,
          ),
          throwsA(isA<TimeoutException>()),
        );
        final nextActive = expectLater(
          transport.write(
            _serviceUuid,
            _charUuid,
            Uint8List.fromList([2]),
            timeout: const Duration(milliseconds: 100),
          ),
          throwsA(
            isA<UniversalBleException>().having(
              (e) => e.code,
              'code',
              UniversalBleErrorCode.operationCancelled,
            ),
          ),
        );
        final pending = expectLater(
          transport.write(
            _serviceUuid,
            _charUuid,
            Uint8List.fromList([3]),
            timeout: const Duration(seconds: 5),
          ),
          throwsA(
            isA<UniversalBleException>().having(
              (e) => e.code,
              'code',
              UniversalBleErrorCode.operationCancelled,
            ),
          ),
        );

        await active;
        await pending;
        await nextActive;
        await pump();

        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
        );
      },
    );

    test(
      'deviceDisconnected maps and emits disconnected exactly once',
      () async {
        platform.writeError = UniversalBleException(
          code: UniversalBleErrorCode.deviceDisconnected,
          message: 'simulated native disconnect',
        );

        await expectLater(
          transport.write(_serviceUuid, _charUuid, Uint8List.fromList([1])),
          throwsA(isA<DeviceNotConnectedException>()),
        );
        await pump();

        expect(
          observedStates.where(
            (state) => state == device.ConnectionState.disconnected,
          ),
          hasLength(1),
        );
      },
    );
  });

  group('stale disconnect vs queued GATT work', () {
    Future<Object?> startWrite(int byte) => transport
        .write(_serviceUuid, _charUuid, Uint8List.fromList([byte]))
        .then<Object?>((_) => null, onError: (Object error) => error);

    test(
      'stale disconnect update keeps in-flight and queued GATT work alive',
      () async {
        final notifications = <int>[];
        await transport.subscribe(_serviceUuid, _charUuid, (value) {
          notifications.add(value.first);
        });

        platform.hangWrites = true;
        final writeBlocker = Completer<void>();
        platform.writeBlocker = writeBlocker;

        final inFlight = startWrite(1);
        await pumpEventQueue();
        final queued = startWrite(2);
        await pumpEventQueue();
        expect(
          platform.writeCalls,
          1,
          reason: 'the second write must stay queued behind the first',
        );

        // Late physical-id disconnect for a link the OS still reports
        // connected: the event must not dispose the current queue.
        platform.connectionStateResult = BleConnectionState.connected;
        platform.updateConnection(deviceId, false);
        await pumpEventQueue();

        expect(
          platform.writeCalls,
          1,
          reason:
              'confirming a live link must not dispatch queued work while the '
              'in-flight write is still running',
        );

        writeBlocker.complete();
        expect(await inFlight, isNull);
        expect(
          await queued,
          isNull,
          reason: 'a stale disconnect event must not cancel queued work',
        );
        await pumpEventQueue();

        expect(platform.writeCalls, 2);
        expect(
          UniversalBle.getQueueDiagnostics(deviceId).state,
          QueueDiagnosticsState.running,
          reason: 'the device queue must survive a stale event',
        );
        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
        );

        platform.updateCharacteristicValue(
          deviceId,
          _charUuid,
          Uint8List.fromList([7]),
          null,
        );
        await pumpEventQueue();
        expect(notifications, [7]);
      },
    );

    test('genuine disconnect cancels queued GATT work exactly once', () async {
      platform.hangWrites = true;
      final writeBlocker = Completer<void>();
      platform.writeBlocker = writeBlocker;

      final inFlight = startWrite(1);
      await pumpEventQueue();
      final queued = startWrite(2);
      await pumpEventQueue();

      platform.connectionStateResult = BleConnectionState.disconnected;
      platform.updateConnection(deviceId, false);
      await pumpEventQueue();

      expect(await queued, isA<DeviceNotConnectedException>());
      expect(
        platform.writeCalls,
        1,
        reason: 'no operation may start against the dead link',
      );
      expect(
        observedStates.where(
          (state) => state == device.ConnectionState.disconnected,
        ),
        hasLength(1),
      );

      writeBlocker.complete();
      expect(await inFlight, isNull);
      await pumpEventQueue();
      expect(
        platform.writeCalls,
        1,
        reason: 'a failed connection must not dispatch later work',
      );

      platform.connectionStateResult = BleConnectionState.connected;
      platform.updateConnection(deviceId, true);
      await pumpEventQueue();
      expect(observedStates, contains(device.ConnectionState.connected));

      platform.hangWrites = false;
      await transport.write(_serviceUuid, _charUuid, Uint8List.fromList([3]));
      expect(platform.writeCalls, 2);
    });

    test('genuine disconnect still cancels queued work while the link probe is '
        'pending', () async {
      platform.hangWrites = true;
      final writeBlocker = Completer<void>();
      platform.writeBlocker = writeBlocker;
      final probe = Completer<BleConnectionState>();
      platform.connectionStateBlocker = probe;

      final inFlight = startWrite(1);
      await pumpEventQueue();
      final queued = startWrite(2);
      await pumpEventQueue();

      platform.updateConnection(deviceId, false);
      await pumpEventQueue();

      writeBlocker.complete();
      expect(await inFlight, isNull);
      await pumpEventQueue();
      expect(
        platform.writeCalls,
        1,
        reason: 'queued work must stay held until the disconnect is confirmed',
      );

      probe.complete(BleConnectionState.disconnected);
      await pumpEventQueue();
      expect(await queued, isA<DeviceNotConnectedException>());
      expect(platform.writeCalls, 1);
    });
  });

  group('advertising-while-connected detection (fix 2)', () {
    test(
      'own advert + OS reporting disconnected → emits disconnected',
      () async {
        platform.connectionStateResult = BleConnectionState.disconnected;

        platform.updateScanResult(bleDevice(deviceId));
        await pump();

        expect(observedStates, contains(device.ConnectionState.disconnected));
      },
    );

    test('own advert + OS reporting connected → no teardown', () async {
      platform.connectionStateResult = BleConnectionState.connected;

      platform.updateScanResult(bleDevice(deviceId));
      await pump();

      expect(
        observedStates,
        isNot(contains(device.ConnectionState.disconnected)),
      );
      expect(
        platform.getConnectionStateCalls,
        greaterThan(0),
        reason: 'the advert should have triggered an OS probe',
      );
    });

    test('advert for a different device is ignored', () async {
      platform.connectionStateResult = BleConnectionState.disconnected;

      platform.updateScanResult(bleDevice('11:22:33:44:55:66'));
      await pump();

      expect(
        observedStates,
        isNot(contains(device.ConnectionState.disconnected)),
      );
      expect(platform.getConnectionStateCalls, 0);
    });

    test('advert while transport already disconnected is ignored', () async {
      platform.connectionStateResult = BleConnectionState.disconnected;
      platform.updateConnection(deviceId, false);
      await pump(10);
      expect(observedStates, contains(device.ConnectionState.disconnected));
      final probesBefore = platform.getConnectionStateCalls;

      platform.updateScanResult(bleDevice(deviceId));
      await pump();

      expect(
        platform.getConnectionStateCalls,
        probesBefore,
        reason: 'no probe when we already know we are disconnected',
      );
    });

    test(
      'probe completing after reconnect cannot tear down new connection',
      () async {
        platform.connectionStateBlocker = Completer<BleConnectionState>();
        platform.updateScanResult(bleDevice(deviceId));
        await pump(10);
        expect(platform.getConnectionStateCalls, 1);

        await transport.connect();
        platform.hangWrites = true;
        platform.writeBlocker = Completer<void>();
        final active = transport.write(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList([1]),
          timeout: const Duration(seconds: 1),
        );
        final pending = transport.write(
          _serviceUuid,
          _charUuid,
          Uint8List.fromList([2]),
          timeout: const Duration(seconds: 1),
        );
        await pump(10);

        platform.connectionStateBlocker!.complete(
          BleConnectionState.disconnected,
        );
        await pump(10);
        expect(observedStates.last, device.ConnectionState.connected);

        platform.hangWrites = false;
        platform.writeBlocker!.complete();
        await Future.wait([active, pending]);
        expect(platform.writeCalls, 2);
      },
    );

    test('advert probes are throttled', () async {
      platform.connectionStateResult = BleConnectionState.connected;

      platform.updateScanResult(bleDevice(deviceId));
      platform.updateScanResult(bleDevice(deviceId));
      platform.updateScanResult(bleDevice(deviceId));
      await pump();

      expect(
        platform.getConnectionStateCalls,
        1,
        reason:
            'adverts arrive ~1/s during a scan; one probe per '
            'throttle window is enough',
      );
    });
  });

  group('re-subscribe push channel (universal_ble broadcast controller)', () {
    test(
      'stale disconnect update is ignored while native link is connected',
      () async {
        final received = <int>[];
        await transport.subscribe(_serviceUuid, _charUuid, (value) {
          received.add(value.first);
        });
        platform.connectionStateResult = BleConnectionState.connected;
        platform.updateConnection(deviceId, false);
        await pump();
        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
        );
        platform.updateCharacteristicValue(
          deviceId,
          _charUuid,
          Uint8List.fromList([2]),
          null,
        );
        platform.updateCharacteristicValue(
          deviceId,
          _charUuid,
          Uint8List.fromList([3]),
          null,
        );
        await pump();
        expect(received, [2, 3]);
      },
    );
    test(
      'plugin replacement resets CCCD and fences old logical unsubscribe',
      () async {
        platform.updateConnectionStateOnLifecycle = true;
        final events = <Map<String, dynamic>>[];
        platform.serviceDiscoveryResults.add([
          BleService('0000180f-0000-1000-8000-00805f9b34fb', []),
        ]);
        final session = PluginBleSession(
          transport: transport,
          authorized: () => true,
          runtimeAlive: () => true,
          eventSink: (event) async {
            events.add(event);
          },
        );
        await session.connect();
        final args = {
          'service': '0000180f-0000-1000-8000-00805f9b34fb',
          'characteristic': _charUuid,
        };
        final first = await session.call(session.id, 'subscribe', args);
        final second = await session.call(session.id, 'subscribe', args);
        await session.call(session.id, 'unsubscribe', {'subscription': first});
        expect(platform.notificationProperties, [
          BleInputProperty.notification,
          BleInputProperty.disabled,
          BleInputProperty.notification,
        ]);
        platform.updateCharacteristicValue(
          deviceId,
          _charUuid,
          Uint8List.fromList([9]),
          null,
        );
        await pump();
        expect(events, hasLength(1));
        expect(events.single['subscription'], second);
        await session.retire();
        await session.closed;
      },
    );

    const service = '0000a000-0000-1000-8000-00805f9b34fb';
    const chars = [
      '0000a00e-0000-1000-8000-00805f9b34fb',
      '0000a005-0000-1000-8000-00805f9b34fb',
      '0000a00b-0000-1000-8000-00805f9b34fb',
      '0000a00d-0000-1000-8000-00805f9b34fb',
      '0000a011-0000-1000-8000-00805f9b34fb',
      '0000a009-0000-1000-8000-00805f9b34fb',
    ];

    void push(String char, int byte) => platform.updateCharacteristicValue(
      deviceId,
      char,
      Uint8List.fromList([byte]),
      null,
    );

    test(
      'single-char re-subscribe: new callback fires, old does not',
      () async {
        final oldReceived = <int>[];
        await transport.subscribe(
          service,
          chars[0],
          (d) => oldReceived.add(d[0]),
        );
        push(chars[0], 1);
        await pump();
        expect(oldReceived, [1]);

        final newReceived = <int>[];
        await transport.subscribe(
          service,
          chars[0],
          (d) => newReceived.add(d[0]),
        );
        push(chars[0], 2);
        await pump();

        expect(newReceived, [
          2,
        ], reason: 'the re-subscribed callback must receive the push');
        expect(oldReceived, [
          1,
        ], reason: 'the cancelled callback must NOT receive the push');
      },
    );

    test('sequential 6-char re-subscribe: all new callbacks fire (≥5 listeners '
        'always remain, so onCancel:close never fires mid-sequence)', () async {
      final oldReceived = <int, List<int>>{};
      final newReceived = <int, List<int>>{};
      for (var i = 0; i < chars.length; i++) {
        oldReceived[i] = [];
        newReceived[i] = [];
        await transport.subscribe(
          service,
          chars[i],
          (d) => oldReceived[i]!.add(d[0]),
        );
      }
      for (var i = 0; i < chars.length; i++) {
        push(chars[i], i + 1);
      }
      await pump();
      for (var i = 0; i < chars.length; i++) {
        expect(oldReceived[i], [i + 1]);
      }

      for (var i = 0; i < chars.length; i++) {
        await transport.subscribe(
          service,
          chars[i],
          (d) => newReceived[i]!.add(d[0]),
        );
      }
      for (var i = 0; i < chars.length; i++) {
        push(chars[i], (i + 1) * 10);
      }
      await pump();

      for (var i = 0; i < chars.length; i++) {
        expect(newReceived[i], [
          (i + 1) * 10,
        ], reason: 'new callback for ${chars[i]} must receive the push');
        expect(oldReceived[i], [
          i + 1,
        ], reason: 'old callback for ${chars[i]} must NOT receive the push');
      }
    });

    test(
      'setNotifiable throwing on 2nd call surfaces the error, not silent',
      () async {
        platform.throwOnSecondSetNotifiable = true;

        await transport.subscribe(service, chars[0], (_) {});

        await expectLater(
          transport.subscribe(service, chars[0], (_) {}),
          throwsA(isA<UniversalBleException>()),
        );
      },
    );

    test(
      'reset disables and re-enables CCCD without dropping listener',
      () async {
        final received = <int>[];
        await transport.subscribe(service, chars[0], (data) {
          received.add(data[0]);
        });

        final reset = transport.resetSubscription(service, chars[0], (_) {});
        await pump(20);
        push(chars[0], 1);
        await pump(20);
        await reset;

        expect(received, [1]);
        expect(platform.notificationProperties, [
          BleInputProperty.notification,
          BleInputProperty.disabled,
          BleInputProperty.notification,
        ]);
      },
    );

    test(
      'timed-out reset blocks replacement work until native completion',
      () async {
        await transport.subscribe(service, chars[0], (_) {});
        platform.notifiableBlocker = Completer<void>();
        platform.emitDisconnectEvent = false;

        await expectLater(
          transport.resetSubscription(service, chars[0], (_) {}),
          throwsA(isA<TimeoutException>()),
        );
        await expectLater(transport.disconnect(), throwsA(anything));

        expect(
          UniversalBle.getQueueDiagnostics(deviceId).state,
          QueueDiagnosticsState.faulted,
        );
        expect(
          observedStates,
          isNot(contains(device.ConnectionState.disconnected)),
        );
        await expectLater(transport.connect(), throwsA(isA<StateError>()));
        await expectLater(
          transport.write(
            service,
            chars[0],
            Uint8List.fromList([1]),
            timeout: _writeTimeout,
          ),
          throwsA(isA<UniversalBleException>()),
        );
        expect(platform.connectCalls, 1);
        expect(platform.writeCalls, 0);

        platform.notifiableBlocker!.complete();
        await pump(100);

        await transport.write(
          service,
          chars[0],
          Uint8List.fromList([2]),
          timeout: _writeTimeout,
        );
        expect(platform.writeCalls, 1);
      },
      timeout: const Timeout(Duration(seconds: 5)),
    );

    test('disconnect cancels listeners without writing CCCDs', () async {
      final received = <int>[];
      await transport.subscribe(
        service,
        chars[0],
        (data) => received.add(data[0]),
      );

      await transport.disconnect();
      push(chars[0], 1);
      await pump();

      expect(received, isEmpty);
      expect(platform.notificationProperties, [BleInputProperty.notification]);
      expect(platform.disconnectCalls, [deviceId]);
    });
  });

  group('Linux stale service recovery', () {
    Future<
      (
        UniversalBleTransport,
        List<device.ConnectionState>,
        StreamSubscription<device.ConnectionState>,
      )
    >
    createLinuxTransport({Duration cacheRefreshScan = Duration.zero}) async {
      final linux = UniversalBleTransport(
        device: bleDevice('$deviceId-linux'),
        isLinuxOverride: true,
        bluezPostConnectDelay: Duration.zero,
        bluezScanSettleDelay: Duration.zero,
        bluezCacheRefreshScan: cacheRefreshScan,
        faultRecoveryDisconnectTimeout: const Duration(milliseconds: 100),
      );
      final states = <device.ConnectionState>[];
      final subscription = linux.connectionState.listen(states.add);
      platform.updateConnectionStateOnLifecycle = true;
      await linux.connect();
      await pump(10);
      return (linux, states, subscription);
    }

    UniversalBleException unresolved() => UniversalBleException(
      code: UniversalBleErrorCode.servicesNotResolved,
      message: 'stale',
    );

    test('successful recovery hides the maintenance disconnect', () async {
      final (linux, states, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.serviceDiscoveryResults.addAll([
        unresolved(),
        <BleService>[BleService(_serviceUuid, [])],
      ]);

      final services = await linux.discoverServices();

      expect(services, [_serviceUuid]);
      expect(platform.clearGattCacheCalls, 1);
      expect(states, isNot(contains(device.ConnectionState.disconnected)));
    });

    test('cache refresh advert does not cancel recovery', () async {
      final (linux, states, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.scanResult = bleDevice(linux.id);
      platform.serviceDiscoveryResults.addAll([
        unresolved(),
        <BleService>[BleService(_serviceUuid, [])],
      ]);
      final connectCallsBeforeRecovery = platform.connectCalls;
      var teardownCalls = 0;
      final teardownSubscription = linux.connectionState
          .where((state) => state == device.ConnectionState.disconnected)
          .listen((_) {
            teardownCalls++;
            unawaited(linux.disconnect());
          });
      addTearDown(teardownSubscription.cancel);

      final services = await linux.discoverServices();

      expect(services, [_serviceUuid]);
      expect(states, isNot(contains(device.ConnectionState.disconnected)));
      expect(teardownCalls, 0);
      expect(platform.disconnectCalls, [linux.id]);
      expect(platform.connectCalls, connectCallsBeforeRecovery + 1);
    });

    test('second unresolved result disconnects exactly once', () async {
      final (linux, states, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.serviceDiscoveryResults.addAll([unresolved(), unresolved()]);

      await expectLater(
        linux.discoverServices(),
        throwsA(
          isA<UniversalBleException>().having(
            (error) => error.code,
            'code',
            UniversalBleErrorCode.servicesNotResolved,
          ),
        ),
      );

      await pump(10);
      expect(
        states.where((state) => state == device.ConnectionState.disconnected),
        hasLength(1),
      );
    });

    test('explicit disconnect cancels maintenance before reconnect', () async {
      final (linux, _, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.clearGattCacheBlocker = Completer<void>();
      platform.serviceDiscoveryResults.add(unresolved());
      final connectCallsBeforeDiscovery = platform.connectCalls;

      final discovery = linux.discoverServices();
      while (platform.clearGattCacheCalls == 0) {
        await pump(1);
      }
      final disconnect = linux.disconnect();
      platform.clearGattCacheBlocker!.complete();

      await expectLater(
        discovery,
        throwsA(
          isA<UniversalBleException>().having(
            (error) => error.code,
            'code',
            UniversalBleErrorCode.operationCancelled,
          ),
        ),
      );
      await disconnect;
      expect(platform.connectCalls, connectCallsBeforeDiscovery);
    });

    test('confirmed disconnect cancels maintenance before reconnect', () async {
      final (linux, states, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.clearGattCacheBlocker = Completer<void>();
      platform.serviceDiscoveryResults.add(unresolved());
      final connectCallsBeforeDiscovery = platform.connectCalls;

      final discovery = linux.discoverServices();
      while (platform.clearGattCacheCalls == 0) {
        await pump(1);
      }
      final disconnect = linux.disconnectConfirmed();
      platform.clearGattCacheBlocker!.complete();

      await expectLater(
        discovery,
        throwsA(
          isA<UniversalBleException>().having(
            (error) => error.code,
            'code',
            UniversalBleErrorCode.operationCancelled,
          ),
        ),
        reason: 'CONFIRMED_TEARDOWN_CANCELS_RECOVERY_BEFORE_RECONNECT',
      );
      await disconnect;
      expect(
        platform.connectCalls,
        connectCallsBeforeDiscovery,
        reason: 'CONFIRMED_TEARDOWN_CANCELS_RECOVERY_BEFORE_RECONNECT',
      );
      expect(platform.disconnectCalls, contains(linux.id));
      await pump(10);
      expect(states, contains(device.ConnectionState.disconnected));
    });

    test('queued discovery is cancelled before entry by pending confirmed '
        'teardown', () async {
      final (linux, states, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.serviceDiscoveryResults.add(unresolved());
      final discoveryCallsBefore = platform.discoverServicesCalls;
      final connectCallsBefore = platform.connectCalls;

      final discovery = linux.discoverServices();
      final disconnect = linux.disconnectConfirmed();

      await expectLater(
        discovery,
        throwsA(
          isA<UniversalBleException>().having(
            (error) => error.code,
            'code',
            UniversalBleErrorCode.operationCancelled,
          ),
        ),
        reason: 'QUEUED_DISCOVERY_CANCELLED_BY_CONFIRMED_TEARDOWN',
      );
      await disconnect;
      expect(
        platform.discoverServicesCalls,
        discoveryCallsBefore,
        reason: 'QUEUED_DISCOVERY_CANCELLED_BY_CONFIRMED_TEARDOWN',
      );
      expect(
        platform.connectCalls,
        connectCallsBefore,
        reason: 'QUEUED_DISCOVERY_CANCELLED_BY_CONFIRMED_TEARDOWN',
      );
      expect(platform.disconnectCalls, contains(linux.id));
      await pump(10);
      expect(states, contains(device.ConnectionState.disconnected));
    });

    test(
      'queued discovery is cancelled before entry by pending disposal',
      () async {
        final (linux, _, subscription) = await createLinuxTransport();
        addTearDown(subscription.cancel);
        addTearDown(linux.dispose);
        platform.serviceDiscoveryResults.add(unresolved());
        final discoveryCallsBefore = platform.discoverServicesCalls;
        final connectCallsBefore = platform.connectCalls;

        final discovery = linux.discoverServices();
        final dispose = linux.dispose();

        await expectLater(
          discovery,
          throwsA(
            isA<UniversalBleException>().having(
              (error) => error.code,
              'code',
              UniversalBleErrorCode.operationCancelled,
            ),
          ),
          reason: 'QUEUED_DISCOVERY_CANCELLED_BY_DISPOSE',
        );
        await dispose;
        expect(
          platform.discoverServicesCalls,
          discoveryCallsBefore,
          reason: 'QUEUED_DISCOVERY_CANCELLED_BY_DISPOSE',
        );
        expect(
          platform.connectCalls,
          connectCallsBefore,
          reason: 'QUEUED_DISCOVERY_CANCELLED_BY_DISPOSE',
        );
      },
    );

    test('queued discovery behind a healthy connect still recovers', () async {
      final linux = UniversalBleTransport(
        device: bleDevice('$deviceId-linux-queued'),
        isLinuxOverride: true,
        bluezPostConnectDelay: Duration.zero,
        bluezScanSettleDelay: Duration.zero,
        bluezCacheRefreshScan: Duration.zero,
        faultRecoveryDisconnectTimeout: const Duration(milliseconds: 100),
      );
      final states = <device.ConnectionState>[];
      final subscription = linux.connectionState.listen(states.add);
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.updateConnectionStateOnLifecycle = true;
      platform.serviceDiscoveryResults.addAll([
        unresolved(),
        <BleService>[BleService(_serviceUuid, [])],
      ]);
      final connectCallsBefore = platform.connectCalls;

      final connect = linux.connect();
      final discovery = linux.discoverServices();
      await connect;
      final services = await discovery;

      expect(services, [
        _serviceUuid,
      ], reason: 'QUEUED_DISCOVERY_AFTER_CONNECT_STILL_WORKS');
      expect(
        platform.connectCalls,
        connectCallsBefore + 2,
        reason: 'QUEUED_DISCOVERY_AFTER_CONNECT_STILL_WORKS',
      );
      expect(platform.clearGattCacheCalls, 1);
    });

    test('disconnect during initial discovery prevents reconnect', () async {
      final (linux, _, subscription) = await createLinuxTransport();
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.serviceDiscoveryBlocker = Completer<void>();
      platform.serviceDiscoveryResults.add(unresolved());
      final connectCallsBeforeDiscovery = platform.connectCalls;

      final discovery = linux.discoverServices();
      while (platform.discoverServicesCalls == 0) {
        await pump(1);
      }
      final disconnect = linux.disconnect();
      platform.serviceDiscoveryBlocker!.complete();

      await expectLater(
        discovery,
        throwsA(
          isA<UniversalBleException>().having(
            (error) => error.code,
            'code',
            UniversalBleErrorCode.operationCancelled,
          ),
        ),
      );
      await disconnect;
      expect(platform.connectCalls, connectCallsBeforeDiscovery);
      expect(platform.clearGattCacheCalls, 0);
    });

    test('disconnect during refresh scan stops the scan', () async {
      final (linux, _, subscription) = await createLinuxTransport(
        cacheRefreshScan: const Duration(milliseconds: 50),
      );
      addTearDown(subscription.cancel);
      addTearDown(linux.dispose);
      platform.serviceDiscoveryResults.add(unresolved());

      final discovery = linux.discoverServices();
      while (!platform.scanning) {
        await pump(1);
      }
      final stopCallsBeforeCancellation = platform.stopScanCalls;
      final disconnect = linux.disconnect();

      await expectLater(
        discovery,
        throwsA(
          isA<UniversalBleException>().having(
            (error) => error.code,
            'code',
            UniversalBleErrorCode.operationCancelled,
          ),
        ),
      );
      await disconnect;
      expect(platform.stopScanCalls, greaterThan(stopCallsBeforeCancellation));
      expect(platform.scanning, isFalse);
    });
  });
}
