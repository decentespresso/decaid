import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/plugins/plugin_ble_session.dart';
import 'package:reaprime/src/plugins/plugin_device_contract.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/services/ble/universal_ble_transport.dart';
import 'package:universal_ble/universal_ble.dart';

import '../helpers/plugin_ble_fixture.dart';
import 'plugin_manager_ble_test.dart' show bleSensorManifest, bleSensorSource;
import 'plugin_test_helpers.dart';

class _BlueZServiceRecoveryPlatform extends PluginBleFixturePlatform {
  final clearGattCacheStarted = Completer<void>();
  Completer<void>? clearGattCacheBlocker;
  Completer<void>? secondDisconnectBlocker;
  int clearGattCacheCalls = 0;
  int nativeDisconnectCalls = 0;
  int discoverServicesCalls = 0;

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors,
  ) async {
    discoverServicesCalls++;
    if (discoverServicesCalls == 1) {
      throw UniversalBleException(
        code: UniversalBleErrorCode.servicesNotResolved,
        message: 'stale host inventory',
      );
    }
    return [BleService('0000180f-0000-1000-8000-00805f9b34fb', [])];
  }

  @override
  Future<void> clearGattCache(String deviceId) async {
    clearGattCacheCalls++;
    if (!clearGattCacheStarted.isCompleted) clearGattCacheStarted.complete();
    await clearGattCacheBlocker?.future;
  }

  @override
  Future<void> disconnect(String deviceId) async {
    nativeDisconnectCalls++;
    if (nativeDisconnectCalls == 2 && secondDisconnectBlocker != null) {
      await secondDisconnectBlocker!.future;
    }
    await super.disconnect(deviceId);
  }
}

Future<void> _waitFor(bool Function() condition) async {
  for (var attempt = 0; attempt < 400 && !condition(); attempt++) {
    // real-time-test: transport recovery settles on the real event loop; bounded 400x1ms poll for a condition with no future to await
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

/// Platform recovery is owned by the transport, not by the plugin host.
///
/// The configured BlueZ recovery sequence - first connect fails, device cache
/// refresh with its own scan, retry, post-connect settle - is longer than the
/// plugin invocation timeout here, so a plugin-imposed deadline would kill a
/// recovery the transport considers healthy. Fake time advances the whole
/// sequence and the native operation log proves the order it ran in.
void main() {
  const pluginTimeout = Duration(milliseconds: 200);

  test('BlueZ recovery may exceed the plugin invocation timeout', () {
    final platform = PluginBleFixturePlatform()..connectFailures = 1;
    UniversalBle.setInstance(platform);
    UniversalBle.queueType = QueueType.perDevice;
    addTearDown(() {
      UniversalBle.clearQueue();
      UniversalBle.queueType = QueueType.global;
    });

    fakeAsync((async) {
      final manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        deviceInvocationTimeout: pluginTimeout,
      );
      Object? loadError;
      manager
          .loadPlugin(
            id: 'ble.sensor',
            manifest: bleSensorManifest(),
            settings: {},
            jsCode: bleSensorSource,
          )
          .then(
            (_) {},
            onError: (Object error) {
              loadError = error;
            },
          );
      async.elapse(const Duration(seconds: 1));
      expect(loadError, isNull, reason: 'the sensor fixture must load');

      final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
      Sensor? sensor;
      var settled = false;
      Object? outcome;
      manager.bleService
          .createCandidate(
            driver: manager.bleService.registry.decide(evidence).drivers.single,
            physicalId: 'AA:BB',
            evidence: evidence,
            admit: () => true,
            createTransport: () => UniversalBleTransport(
              device: BleDevice(deviceId: 'AA:BB', name: 'Fixture'),
              isAndroidOverride: false,
              isLinuxOverride: true,
              bluezScanSettleDelay: const Duration(milliseconds: 60),
              bluezCacheRefreshScan: const Duration(milliseconds: 90),
              bluezPostConnectDelay: const Duration(milliseconds: 60),
            ),
          )
          .then((device) {
            sensor = device as Sensor;
            return sensor!.onConnect();
          })
          .then(
            (_) {
              settled = true;
            },
            onError: (Object error) {
              settled = true;
              outcome = error;
            },
          );

      async.elapse(const Duration(seconds: 30));

      expect(
        settled,
        isTrue,
        reason:
            'the recovery must complete inside the transport policy even '
            'though it outlives the plugin invocation timeout',
      );
      expect(outcome, isNull);
      expect(
        async.elapsed,
        greaterThan(pluginTimeout),
        reason: 'the exercised recovery is longer than the plugin budget',
      );
      expect(
        platform.connectCalls,
        2,
        reason: 'the first acquisition fails and the retry is the second one',
      );

      final operations = platform.operations;
      final firstConnect = operations.indexOf('connect');
      final refreshScan = operations.indexOf('startScan', firstConnect + 1);
      final retry = operations.indexOf('connect', firstConnect + 1);
      final hostVerification = operations.indexOf('discoverServices');
      expect(firstConnect, greaterThanOrEqualTo(0));
      expect(
        refreshScan,
        greaterThan(firstConnect),
        reason: 'the device cache refresh scans before the retry',
      );
      expect(
        retry,
        greaterThan(refreshScan),
        reason: 'the retry follows the cache-refresh scan',
      );
      expect(
        hostVerification,
        greaterThan(retry),
        reason: 'host verification starts only after recovery connects',
      );
      expect(
        operations.where((operation) => operation == 'discoverServices').length,
        1,
        reason: 'plugin discovery reuses the verified host inventory',
      );
      expect(
        platform.scanFilters.length,
        greaterThanOrEqualTo(1),
        reason: 'the device cache refresh ran its own scan',
      );

      manager.dispose().ignore();
      async.elapse(const Duration(seconds: 2));
    });
  });

  test(
    'plugin teardown cancels BlueZ service recovery before physical reconnect',
    () async {
      final platform = _BlueZServiceRecoveryPlatform();
      UniversalBle.setInstance(platform);
      UniversalBle.queueType = QueueType.perDevice;
      addTearDown(() {
        UniversalBle.clearQueue();
        UniversalBle.queueType = QueueType.global;
      });
      final manager = PluginManager(kvStore: FakeKeyValueStoreService());
      addTearDown(manager.dispose);
      final bound = manager.emitStream.firstWhere(
        (event) => event['event'] == 'bound',
      );
      await manager.loadPlugin(
        id: 'ble.sensor',
        manifest: bleSensorManifest(),
        settings: {},
        jsCode: bleSensorSource,
      );
      await bound.timeout(const Duration(seconds: 2));
      final events = <Map<String, dynamic>>[];
      final eventSubscription = manager.emitStream.listen(events.add);
      addTearDown(eventSubscription.cancel);
      final cacheBlocker = platform.clearGattCacheBlocker = Completer<void>();
      final teardownBlocker = platform.secondDisconnectBlocker =
          Completer<void>();
      addTearDown(() {
        if (!cacheBlocker.isCompleted) cacheBlocker.complete();
        if (!teardownBlocker.isCompleted) teardownBlocker.complete();
      });

      final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
      final sensor = await manager.bleService.createCandidate(
        driver: manager.bleService.registry.decide(evidence).drivers.single,
        physicalId: 'AA:BB',
        evidence: evidence,
        admit: () => true,
        createTransport: () => UniversalBleTransport(
          device: BleDevice(deviceId: 'AA:BB', name: 'Fixture'),
          isAndroidOverride: false,
          isLinuxOverride: true,
          bluezScanSettleDelay: Duration.zero,
          bluezCacheRefreshScan: Duration.zero,
          bluezPostConnectDelay: Duration.zero,
        ),
      ) as Sensor;
      final connecting = sensor.onConnect().then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      await platform.clearGattCacheStarted.future.timeout(
        const Duration(seconds: 2),
      );
      expect(
        platform.connectCalls,
        1,
        reason: 'BLUEZ_RECOVERY_TEARDOWN_BEFORE_RECONNECT',
      );

      final unloading = manager.unloadPlugin('ble.sensor');
      expect(
        manager.bleService.registry.isClaimed('AA:BB'),
        isTrue,
        reason: 'BLUEZ_RECOVERY_CLAIM_HELD_UNTIL_CONFIRMED_TEARDOWN',
      );
      cacheBlocker.complete();
      await _waitFor(() => platform.nativeDisconnectCalls >= 2);
      expect(
        platform.nativeDisconnectCalls,
        2,
        reason: 'BLUEZ_RECOVERY_CLAIM_HELD_UNTIL_CONFIRMED_TEARDOWN',
      );
      expect(
        manager.bleService.registry.isClaimed('AA:BB'),
        isTrue,
        reason: 'BLUEZ_RECOVERY_CLAIM_HELD_UNTIL_CONFIRMED_TEARDOWN',
      );
      teardownBlocker.complete();
      await unloading.timeout(const Duration(seconds: 2));
      expect(
        await connecting.timeout(const Duration(seconds: 2)),
        isNotNull,
        reason: 'BLUEZ_RECOVERY_TEARDOWN_BEFORE_RECONNECT',
      );

      expect(
        platform.connectCalls,
        1,
        reason: 'BLUEZ_RECOVERY_TEARDOWN_BEFORE_RECONNECT',
      );
      expect(
        events.where((event) => event['event'] == 'connecting'),
        isEmpty,
        reason: 'BLUEZ_RECOVERY_NO_PLUGIN_CONNECT_CALLBACK',
      );
      expect(
        events.where((event) => event['event'] == 'services'),
        isEmpty,
        reason: 'BLUEZ_RECOVERY_NO_PLUGIN_CONNECT_CALLBACK',
      );
      await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));
      expect(
        manager.bleService.registry.isClaimed('AA:BB'),
        isFalse,
        reason: 'BLUEZ_RECOVERY_CLAIM_RELEASED_AFTER_TEARDOWN',
      );
      expect(
        manager.bleService.registry.activeBindingCount,
        0,
        reason: 'BLUEZ_RECOVERY_CLAIM_RELEASED_AFTER_TEARDOWN',
      );
    },
  );

  test(
    'direct adapter disposal cancels BlueZ service recovery before reconnect',
    () async {
      final platform = _BlueZServiceRecoveryPlatform();
      UniversalBle.setInstance(platform);
      UniversalBle.queueType = QueueType.perDevice;
      addTearDown(() {
        UniversalBle.clearQueue();
        UniversalBle.queueType = QueueType.global;
      });
      final manager = PluginManager(kvStore: FakeKeyValueStoreService());
      addTearDown(manager.dispose);
      final bound = manager.emitStream.firstWhere(
        (event) => event['event'] == 'bound',
      );
      await manager.loadPlugin(
        id: 'ble.sensor',
        manifest: bleSensorManifest(),
        settings: {},
        jsCode: bleSensorSource,
      );
      await bound.timeout(const Duration(seconds: 2));
      final events = <Map<String, dynamic>>[];
      final eventSubscription = manager.emitStream.listen(events.add);
      addTearDown(eventSubscription.cancel);
      final cacheBlocker = platform.clearGattCacheBlocker = Completer<void>();
      final teardownBlocker = platform.secondDisconnectBlocker =
          Completer<void>();
      addTearDown(() {
        if (!cacheBlocker.isCompleted) cacheBlocker.complete();
        if (!teardownBlocker.isCompleted) teardownBlocker.complete();
      });

      final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
      final sensor = await manager.bleService.createCandidate(
        driver: manager.bleService.registry.decide(evidence).drivers.single,
        physicalId: 'AA:BB',
        evidence: evidence,
        admit: () => true,
        createTransport: () => UniversalBleTransport(
          device: BleDevice(deviceId: 'AA:BB', name: 'Fixture'),
          isAndroidOverride: false,
          isLinuxOverride: true,
          bluezScanSettleDelay: Duration.zero,
          bluezCacheRefreshScan: Duration.zero,
          bluezPostConnectDelay: Duration.zero,
        ),
      ) as Sensor;
      final connecting = sensor.onConnect().then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      await platform.clearGattCacheStarted.future.timeout(
        const Duration(seconds: 2),
      );
      expect(
        platform.connectCalls,
        1,
        reason: 'DIRECT_DISPOSE_CANCELS_BLUEZ_RECOVERY',
      );

      await (sensor as PluginDeviceAdapter).dispose().timeout(
        const Duration(seconds: 2),
      );
      expect(
        platform.connectCalls,
        1,
        reason: 'DIRECT_DISPOSE_CANCELS_BLUEZ_RECOVERY',
      );
      expect(
        manager.bleService.registry.isClaimed('AA:BB'),
        isTrue,
        reason: 'DIRECT_DISPOSE_HOLDS_CLAIM_UNTIL_CONFIRMED_TEARDOWN',
      );

      cacheBlocker.complete();
      final outcome = await connecting.timeout(
        const Duration(seconds: 2),
        onTimeout: () => TimeoutException('connect still blocked'),
      );
      expect(
        outcome,
        isA<PluginBleException>(),
        reason: 'DIRECT_DISPOSE_CANCELS_BLUEZ_RECOVERY',
      );
      await _waitFor(() => platform.nativeDisconnectCalls >= 2);
      expect(
        platform.nativeDisconnectCalls,
        2,
        reason: 'DIRECT_DISPOSE_HOLDS_CLAIM_UNTIL_CONFIRMED_TEARDOWN',
      );
      expect(
        manager.bleService.registry.isClaimed('AA:BB'),
        isTrue,
        reason: 'DIRECT_DISPOSE_HOLDS_CLAIM_UNTIL_CONFIRMED_TEARDOWN',
      );
      expect(
        platform.connectCalls,
        1,
        reason: 'DIRECT_DISPOSE_CANCELS_BLUEZ_RECOVERY',
      );
      expect(events, isEmpty, reason: 'DIRECT_DISPOSE_NO_PLUGIN_CALLBACKS');

      teardownBlocker.complete();
      await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));
      expect(
        manager.bleService.registry.isClaimed('AA:BB'),
        isFalse,
        reason: 'DIRECT_DISPOSE_RELEASES_CLAIM_AFTER_TEARDOWN',
      );
      expect(
        manager.bleService.registry.activeBindingCount,
        0,
        reason: 'DIRECT_DISPOSE_RELEASES_CLAIM_AFTER_TEARDOWN',
      );
    },
  );
}
