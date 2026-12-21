import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart' as domain;
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/grinder_device.dart';
import 'package:reaprime/src/models/device/watch_filter.dart';
import 'package:reaprime/src/plugins/plugin_ble_matcher.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/plugins/plugin_ble_session.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/services/universal_ble_discovery_service.dart';
import 'package:universal_ble/universal_ble.dart';

import '../helpers/plugin_ble_fixture.dart';
import 'plugin_test_helpers.dart';

const _mt80PluginId = 'bookoo-mt80.reaplugin';
const _mt80ServiceUuid = '0000ffff-0000-1000-8000-00805f9b34fb';
const _uuidOnlyPluginId = 'ffff-uuid-only.reaplugin';

PluginManifest _mt80Manifest() => PluginManifest.fromJson({
  'id': _mt80PluginId,
  'name': 'Bookoo MT80',
  'author': 'test',
  'description': 'MT80 isolation fixture',
  'version': '0.2.8',
  'apiVersion': 1,
  'permissions': ['emit', 'transport.ble'],
  'drivers': [
    {
      'id': 'grinder',
      'type': 'grinder',
      'capabilities': ['startStop'],
      'ble': {
        'match': {
          'name': {'contains': 'MT80'},
        },
      },
    },
  ],
  'settings': {},
  'api': [],
});

String _mt80Source() =>
    '''
function createPlugin(host) {
  const protectedVariants = [
    'a000',
    'A000',
    '0000a000',
    '0000A000',
    '0000a000-0000-1000-8000-00805f9b34fb',
    '0000A000-0000-1000-8000-00805F9B34FB',
    '0000a000-0000-1000-8000-00805f9B34Fb'
  ];
  return {
    id: '$_mt80PluginId',
    async onLoad() {
      await host.devices.bindDriver('grinder', {
        create(device) {
          globalThis.mt80CreateCount = (globalThis.mt80CreateCount || 0) + 1;
          let context;
          const attempt = async (gatt, operation, service) => {
            try {
              if (operation === 'read') {
                await gatt.read(service, 'ff01');
              } else if (operation === 'write') {
                await gatt.writeWithResponse(service, 'ff01', 'AQ==');
              } else {
                const subscription = await gatt.subscribe(service, 'ff01', () => {});
                await subscription.unsubscribe();
              }
              return operation + ':' + service + ':allowed';
            } catch (error) {
              return operation + ':' + service + ':' + error.code;
            }
          };
          return {
            async connect(session) {
              context = session;
              globalThis.mt80ConnectCount = (globalThis.mt80ConnectCount || 0) + 1;
              const services = await session.gatt.discoverServices();
              host.emit('mt80Connected', services);
              globalThis.mt80RunProtected = async () => {
                const attempts = [];
                for (const service of protectedVariants) {
                  attempts.push(await attempt(context.gatt, 'read', service));
                  attempts.push(await attempt(context.gatt, 'write', service));
                  attempts.push(await attempt(context.gatt, 'subscribe', service));
                }
                const value = await context.gatt.read('ffff', 'ff01');
                const subscription = await context.gatt.subscribe('ffff', 'ff02', () => {});
                await subscription.unsubscribe();
                await context.gatt.writeWithResponse('ffff', 'ff01', 'AQ==');
                attempts.push('valid:' + value);
                host.emit('mt80Attempts', attempts);
              };
              await session.gatt.subscribe('ffff', 'ff03', async data => {
                await session.publish({state: 'idle'});
              });
              await session.publish({state: 'idle'});
            },
            async disconnect(cleanup) {
              globalThis.mt80DisconnectCount =
                (globalThis.mt80DisconnectCount || 0) + 1;
              if (!cleanup || !cleanup.gatt) return;
              const outcomes = [];
              for (const service of protectedVariants) {
                outcomes.push(await attempt(cleanup.gatt, 'read', service));
                outcomes.push(await attempt(cleanup.gatt, 'write', service));
                outcomes.push(await attempt(cleanup.gatt, 'subscribe', service));
              }
              outcomes.push(await attempt(cleanup.gatt, 'subscribe', 'ffff'));
              await cleanup.gatt.writeWithResponse('ffff', 'ff01', 'Ag==');
              outcomes.push('valid-cleanup-write');
              host.emit('mt80Cleanup', outcomes);
            },
            async start() {
              await context.gatt.writeWithResponse('ffff', 'ff01', 'AQ==');
            },
            async stop() {
              await context.gatt.writeWithResponse('ffff', 'ff01', 'Ag==');
            }
          };
        }
      });
      host.emit('mt80Bound', true);
    }
  };
}
''';

PluginManifest _uuidOnlyManifest() => testManifest(
  _uuidOnlyPluginId,
  permissions: {PluginPermissions.emit, PluginPermissions.transportBle},
  drivers: [
    PluginDriverDeclaration(
      id: 'scale',
      type: PluginDriverType.scale,
      ble: PluginBleMatcher.fromJson({
        'serviceUuids': ['ffff'],
      }),
    ),
  ],
);

const _uuidOnlySource =
    '''
function createPlugin(host) {
  return {
    id: '$_uuidOnlyPluginId',
    async onLoad() {
      await host.devices.bindDriver('scale', {
        create() {
          return {
            async connect() {},
            async disconnect() {}
          };
        }
      });
      host.emit('uuidBound', true);
    }
  };
}
''';

Future<void> _loadMt80(PluginManager manager) async {
  final bound = manager.emitStream
      .firstWhere((event) => event['event'] == 'mt80Bound')
      .timeout(const Duration(seconds: 2));
  await manager.loadPlugin(
    id: _mt80PluginId,
    manifest: _mt80Manifest(),
    settings: const {},
    jsCode: _mt80Source(),
  );
  await bound;
}

Future<void> _loadUuidOnly(PluginManager manager) async {
  final bound = manager.emitStream
      .firstWhere((event) => event['event'] == 'uuidBound')
      .timeout(const Duration(seconds: 2));
  await manager.loadPlugin(
    id: _uuidOnlyPluginId,
    manifest: _uuidOnlyManifest(),
    settings: const {},
    jsCode: _uuidOnlySource,
  );
  await bound;
}

class _RecordingTransport extends PluginBleFixtureTransport {
  _RecordingTransport(
    super.physicalId, {
    super.services,
    this.discoveryBlocker,
  });

  final Completer<void>? discoveryBlocker;
  final List<String> calls = [];
  int discoverServicesCalls = 0;

  @override
  Future<List<String>> discoverServices() async {
    discoverServicesCalls++;
    calls.add('discoverServices');
    await discoveryBlocker?.future;
    return super.discoverServices();
  }

  @override
  Future<Uint8List> read(
    String service,
    String characteristic, {
    Duration? timeout,
  }) async {
    calls.add('read:$service:$characteristic');
    return Uint8List.fromList([1]);
  }

  @override
  Future<void> write(
    String service,
    String characteristic,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    calls.add('write:$service:$characteristic:$withResponse');
    await super.write(
      service,
      characteristic,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
  }

  @override
  Future<void> subscribe(
    String service,
    String characteristic,
    void Function(Uint8List) callback,
  ) async {
    calls.add('subscribe:$service:$characteristic');
    await super.subscribe(service, characteristic, callback);
  }

  @override
  Future<void> unsubscribe(String service, String characteristic) async {
    calls.add('unsubscribe:$service:$characteristic');
    await super.unsubscribe(service, characteristic);
  }
}

Future<void> _waitFor(bool Function() condition) async {
  for (var attempt = 0; attempt < 200 && !condition(); attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<String?> _settledDecision(
  UniversalBleDiscoveryService discovery,
  String id,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    final diagnostics = await discovery.diagnostics();
    final entry = (diagnostics['pluginOwnership'] as Map)[id];
    final decision = entry is Map ? entry['decision'] : null;
    if (decision != null && decision != 'pending') return decision as String?;
    // real-time-test: discovery settles on the real event loop; bounded 100x5ms poll of diagnostics with no future to await
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return null;
}

void main() {
  test(
    'MT80 advertising shared FFFF or no services is one verified grinder',
    () async {
      final platform = PluginBleFixturePlatform();
      UniversalBle.setInstance(platform);
      final manager = PluginManager(kvStore: FakeKeyValueStoreService());
      addTearDown(manager.dispose);
      await _loadMt80(manager);
      final transports = <_RecordingTransport>[];
      final discovery = UniversalBleDiscoveryService(
        watchSupportGate: () => true,
        pluginBleService: () => manager.bleService,
        scanDuration: const Duration(milliseconds: 60),
        transportFactory:
            ({
              required device,
              required stopScan,
              required requestLargeMtuNonAndroid,
              required lifecycleGate,
            }) {
              final transport = _RecordingTransport(
                device.deviceId,
                services: const ['ffff'],
              );
              transports.add(transport);
              return transport;
            },
      );
      addTearDown(discovery.dispose);
      final events = <Map<String, dynamic>>[];
      final eventSubscription = manager.emitStream.listen(events.add);
      addTearDown(eventSubscription.cancel);
      final emitted = <String, domain.Device>{};
      final deviceSubscription = discovery.devices.listen((devices) {
        for (final device in devices) {
          emitted[device.deviceId.toLowerCase()] = device;
        }
      });
      addTearDown(deviceSubscription.cancel);
      await discovery.initialize();
      await discovery.startDeviceWatch(const DeviceWatchFilter());

      for (final (address, services) in [
        ('AA:BB', ['FFFF']),
        ('CC:DD', ['0000FFFF-0000-1000-8000-00805F9B34FB']),
        ('EE:FF', <String>[]),
      ]) {
        platform.updateScanResult(
          BleDevice(
            deviceId: address,
            name: 'BOOKOO MT80 9fccd820',
            services: services,
          ),
        );
        final deviceId =
            'plugin:$_mt80PluginId:grinder:${address.toLowerCase()}';
        await _waitFor(() => emitted.containsKey(deviceId));
        expect(
          emitted[deviceId],
          isNotNull,
          reason: 'PLUGIN_FFFF_NAME_ELIGIBILITY $services',
        );
        expect(
          emitted[deviceId]!.implementation,
          DeviceImplementation.plugin,
          reason: 'PLUGIN_FFFF_NAME_ELIGIBILITY $services',
        );
      }

      final pluginDevices = emitted.values.toList();
      expect(pluginDevices, hasLength(3));
      expect(
        pluginDevices.every((device) => device is GrinderDevice),
        isTrue,
        reason: 'PLUGIN_MT80_SINGLE_GRINDER',
      );
      expect(
        pluginDevices.every(
          (device) => device.implementation == DeviceImplementation.plugin,
        ),
        isTrue,
        reason: 'PLUGIN_MT80_SINGLE_GRINDER',
      );
      for (final address in ['aa:bb', 'cc:dd', 'ee:ff']) {
        expect(
          emitted.values
              .where(
                (device) => device.deviceId.toLowerCase().endsWith(':$address'),
              )
              .length,
          1,
          reason: 'PLUGIN_MT80_SINGLE_GRINDER $address',
        );
      }

      for (final address in ['aa:bb', 'cc:dd', 'ee:ff']) {
        final grinder =
            emitted['plugin:$_mt80PluginId:grinder:$address']! as GrinderDevice;
        await grinder.onConnect();
        expect(
          await grinder.connectionState.first,
          domain.ConnectionState.connected,
          reason: 'PLUGIN_MT80_SINGLE_GRINDER $address',
        );
        await grinder.disconnect();
      }
      expect(transports, hasLength(3));
      for (final transport in transports) {
        expect(
          transport.discoverServicesCalls,
          1,
          reason: 'PLUGIN_VERIFIED_INVENTORY_REUSED',
        );
      }
      final connected = events
          .where((event) => event['event'] == 'mt80Connected')
          .toList();
      expect(
        connected,
        hasLength(3),
        reason: 'HOST_VERIFICATION_INVENTORY_PASSED_TO_PLUGIN',
      );
      expect(
        connected.every(
          (event) => (event['payload'] as List).single == _mt80ServiceUuid,
        ),
        isTrue,
        reason: 'HOST_VERIFICATION_INVENTORY_PASSED_TO_PLUGIN',
      );
    },
  );

  test('shared FFFF does not grant UUID-only plugin access and keeps machines native', () async {
    final platform = PluginBleFixturePlatform();
    UniversalBle.setInstance(platform);
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    await _loadMt80(manager);
    await _loadUuidOnly(manager);
    final transports = <_RecordingTransport>[];
    final discovery = UniversalBleDiscoveryService(
      watchSupportGate: () => true,
      pluginBleService: () => manager.bleService,
      scanDuration: const Duration(milliseconds: 60),
      transportFactory:
          ({
            required device,
            required stopScan,
            required requestLargeMtuNonAndroid,
            required lifecycleGate,
          }) {
            final transport = _RecordingTransport(device.deviceId);
            transports.add(transport);
            return transport;
          },
    );
    addTearDown(discovery.dispose);
    final devices = <List<domain.Device>>[];
    final subscription = discovery.devices.listen(devices.add);
    addTearDown(subscription.cancel);
    await discovery.initialize();
    await discovery.startDeviceWatch(const DeviceWatchFilter());

    platform.updateScanResult(
      BleDevice(deviceId: 'AA:BB', name: 'Coffee', services: ['ffff']),
    );
    expect(
      await _settledDecision(discovery, 'aa:bb'),
      'native',
      reason: 'PLUGIN_FFFF_UUID_ONLY_DENIED',
    );
    // real-time-test: absence assertion over a real async scan window; 50ms settle lets any erroneous emission arrive first
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      devices
          .expand((list) => list)
          .where((device) => device.deviceId.toLowerCase().contains('aa:bb')),
      isEmpty,
      reason: 'PLUGIN_FFFF_UUID_ONLY_DENIED',
    );

    for (final (address, name, services) in [
      ('CC:DD', 'DE1', ['ffff']),
      ('EE:FF', 'Bengle', ['ffff']),
      ('11:22', 'nRF5x', ['ffff']),
      ('33:44', 'BOOKOO MT80 9fccd820', ['a000']),
    ]) {
      platform.updateScanResult(
        BleDevice(deviceId: address, name: name, services: services),
      );
      expect(
        await _settledDecision(discovery, address.toLowerCase()),
        'native',
        reason: 'PLUGIN_MACHINE_EVIDENCE_NATIVE $name',
      );
    }
    // real-time-test: absence assertion over a real async scan window; 50ms settle lets any erroneous emission arrive first
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      devices
          .expand((list) => list)
          .where(
            (device) => device.implementation == DeviceImplementation.plugin,
          ),
      isEmpty,
      reason: 'PLUGIN_MACHINE_EVIDENCE_NATIVE',
    );
  });

  test('host A000 discovery rejects authority, releases claim, and re-checks retry and reconnect', () async {
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    await _loadMt80(manager);
    final events = <Map<String, dynamic>>[];
    final subscription = manager.emitStream.listen(events.add);
    addTearDown(subscription.cancel);
    final transports = <_RecordingTransport>[];
    final sequence = [
      const ['ffff', 'a000'],
      const ['ffff'],
      const ['a000'],
    ];
    final evidence = BleAdvertisementEvidence(
      name: 'BOOKOO MT80 9fccd820',
      serviceUuids: const ['ffff'],
    );
    final grinder = await manager.bleService.createCandidate(
      driver: manager.bleService.registry.decide(evidence).drivers.single,
      physicalId: 'AA:BB',
      evidence: evidence,
      admit: () => true,
      createTransport: () {
        final transport = _RecordingTransport(
          'AA:BB',
          services: sequence[transports.length],
        );
        transports.add(transport);
        return transport;
      },
    ) as GrinderDevice;

    await expectLater(
      grinder.onConnect(),
      throwsA(isA<PluginBleException>()),
      reason: 'HOST_VERIFICATION_A000_REJECTED',
    );
    await transports[0].disposed.future.timeout(const Duration(seconds: 2));
    await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));
    expect(
      manager.bleService.registry.isClaimed('AA:BB'),
      isFalse,
      reason: 'VERIFICATION_CLAIM_RELEASED',
    );
    expect(
      manager.bleService.registry.activeBindingCount,
      0,
      reason: 'VERIFICATION_CLAIM_RELEASED',
    );
    expect(
      transports[0].calls.where((call) => call != 'discoverServices'),
      isEmpty,
      reason: 'PLUGIN_A000_OPERATION_BOUNDARY',
    );
    expect(
      events.where((event) => event['event'] == 'mt80Connected'),
      isEmpty,
      reason: 'HOST_VERIFICATION_BEFORE_AUTHORITY',
    );

    await grinder.onConnect();
    expect(await grinder.connectionState.first, ConnectionState.connected);
    expect(transports, hasLength(2));
    expect(
      transports[1].discoverServicesCalls,
      1,
      reason: 'PLUGIN_VERIFIED_INVENTORY_REUSED',
    );
    expect(
      events.where((event) => event['event'] == 'mt80Connected'),
      hasLength(1),
      reason: 'HOST_VERIFICATION_INVENTORY_PASSED_TO_PLUGIN',
    );
    await grinder.disconnect();
    await transports[1].disposed.future.timeout(const Duration(seconds: 2));
    await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));

    await expectLater(
      grinder.onConnect(),
      throwsA(isA<PluginBleException>()),
      reason: 'RECONNECT_HOST_VERIFICATION_A000_REJECTED',
    );
    await transports[2].disposed.future.timeout(const Duration(seconds: 2));
    await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));
    expect(
      transports[2].calls.where((call) => call != 'discoverServices'),
      isEmpty,
      reason: 'RECONNECT_HOST_VERIFICATION_A000_REJECTED',
    );
    expect(
      events.where((event) => event['event'] == 'mt80Connected'),
      hasLength(1),
      reason: 'RECONNECT_HOST_VERIFICATION_A000_REJECTED',
    );
  });

  test('rejected host verification leaves native discovery available after driver removal', () async {
    final platform = PluginBleFixturePlatform();
    UniversalBle.setInstance(platform);
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    await _loadMt80(manager);
    final transports = <_RecordingTransport>[];
    final discovery = UniversalBleDiscoveryService(
      watchSupportGate: () => true,
      pluginBleService: () => manager.bleService,
      scanDuration: const Duration(milliseconds: 60),
      transportFactory:
          ({
            required device,
            required stopScan,
            required requestLargeMtuNonAndroid,
            required lifecycleGate,
          }) {
            final transport = _RecordingTransport(
              device.deviceId,
              services: transports.isEmpty
                  ? const ['0ffe', 'a000']
                  : const ['0ffe'],
            );
            transports.add(transport);
            return transport;
          },
    );
    addTearDown(discovery.dispose);
    final events = <Map<String, dynamic>>[];
    final eventSubscription = manager.emitStream.listen(events.add);
    addTearDown(eventSubscription.cancel);
    await discovery.initialize();
    await discovery.startDeviceWatch(const DeviceWatchFilter());
    final pluginCandidate = discovery.devices
        .map(
          (devices) => devices
              .where(
                (device) => device.deviceId.startsWith('plugin:$_mt80PluginId'),
              )
              .toList(),
        )
        .firstWhere((matches) => matches.isNotEmpty)
        .then((matches) => matches.single);
    platform.updateScanResult(
      BleDevice(
        deviceId: 'AA:BB',
        name: 'BOOKOO MT80 9fccd820',
        services: const ['ffff'],
      ),
    );
    final grinder = await pluginCandidate.timeout(
      const Duration(seconds: 2),
    ) as GrinderDevice;
    await expectLater(
      grinder.onConnect(),
      throwsA(isA<PluginBleException>()),
      reason: 'HOST_VERIFICATION_A000_REJECTED',
    );
    await transports.first.disposed.future.timeout(const Duration(seconds: 2));
    await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));
    expect(
      events.where((event) => event['event'] == 'mt80Connected'),
      isEmpty,
      reason: 'HOST_VERIFICATION_BEFORE_AUTHORITY',
    );
    expect(
      manager.bleService.registry.isClaimed('AA:BB'),
      isFalse,
      reason: 'VERIFICATION_CLAIM_RELEASED',
    );

    final nativeCandidate = discovery.devices
        .map(
          (devices) => devices
              .where(
                (device) =>
                    device.deviceId.toLowerCase().endsWith('aa:bb') &&
                    device.implementation == DeviceImplementation.bookooScale,
              )
              .toList(),
        )
        .firstWhere((matches) => matches.isNotEmpty)
        .then((matches) => matches.single);
    await manager.unloadPlugin(_mt80PluginId);
    final fallback = await nativeCandidate.timeout(const Duration(seconds: 2));
    expect(
      fallback.implementation,
      DeviceImplementation.bookooScale,
      reason: 'PLUGIN_NATIVE_FALLBACK_RETAINED',
    );
    expect(
      manager.bleService.registry.isClaimed('AA:BB'),
      isFalse,
      reason: 'VERIFICATION_CLAIM_RELEASED',
    );
  });

  test('plugin JS direct and cleanup GATT operations cannot reach protected service', () async {
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    await _loadMt80(manager);
    final transport = _RecordingTransport('AA:BB', services: const ['ffff']);
    final evidence = BleAdvertisementEvidence(
      name: 'BOOKOO MT80 9fccd820',
      serviceUuids: const ['ffff'],
    );
    final grinder = await manager.bleService.createCandidate(
      driver: manager.bleService.registry.decide(evidence).drivers.single,
      physicalId: 'AA:BB',
      evidence: evidence,
      admit: () => true,
      createTransport: () => transport,
    ) as GrinderDevice;
    await grinder.onConnect();

    final attemptsEvent = manager.emitStream
        .firstWhere((event) => event['event'] == 'mt80Attempts')
        .timeout(const Duration(seconds: 2));
    final realm = manager.jsRealmOf(_mt80PluginId);
    final evaluation = realm.evaluate('globalThis.mt80RunProtected();');
    expect(evaluation.isError, isFalse);
    while (realm.executePendingJob() > 0) {}
    final attempts = (await attemptsEvent)['payload'] as List;
    expect(attempts.length, 22, reason: 'PLUGIN_A000_JS_BOUNDARY');
    for (final attempt in attempts.cast<String>()) {
      if (attempt.startsWith('valid:')) continue;
      expect(
        attempt.endsWith(':permission_denied'),
        isTrue,
        reason: 'PLUGIN_A000_JS_BOUNDARY $attempt',
      );
    }
    expect(
      attempts.where((attempt) => attempt.toString().contains('allowed')),
      isEmpty,
      reason: 'PLUGIN_A000_JS_BOUNDARY',
    );
    expect(
      transport.calls.where((call) => call.contains('a000')),
      isEmpty,
      reason: 'PLUGIN_A000_JS_BOUNDARY',
    );
    expect(
      transport.calls,
      contains('read:$_mt80ServiceUuid:0000ff01-0000-1000-8000-00805f9b34fb'),
      reason: 'VALID_PLUGIN_OPERATION_CONTROL',
    );
    expect(
      transport.calls,
      contains(
        'write:$_mt80ServiceUuid:0000ff01-0000-1000-8000-00805f9b34fb:true',
      ),
      reason: 'VALID_PLUGIN_OPERATION_CONTROL',
    );

    final cleanupEvent = manager.emitStream
        .firstWhere((event) => event['event'] == 'mt80Cleanup')
        .timeout(const Duration(seconds: 2));
    await grinder.disconnect();
    final cleanup = (await cleanupEvent)['payload'] as List;
    expect(
      cleanup.where((outcome) => outcome.toString().endsWith(':allowed')),
      isEmpty,
      reason: 'PLUGIN_A000_CLEANUP_BOUNDARY',
    );
    expect(
      cleanup.where(
        (outcome) =>
            outcome.toString().endsWith(':permission_denied') ||
            outcome.toString().endsWith(':stale_session'),
      ),
      hasLength(22),
      reason: 'PLUGIN_A000_CLEANUP_BOUNDARY',
    );
    expect(
      cleanup,
      contains('valid-cleanup-write'),
      reason: 'VALID_PLUGIN_OPERATION_CONTROL',
    );
    expect(
      transport.calls.where((call) => call.contains('a000')),
      isEmpty,
      reason: 'PLUGIN_A000_CLEANUP_BOUNDARY',
    );
    expect(
      transport.calls
          .where(
            (call) =>
                call ==
                'write:$_mt80ServiceUuid:0000ff01-0000-1000-8000-00805f9b34fb:true',
          )
          .length,
      2,
      reason: 'VALID_PLUGIN_OPERATION_CONTROL',
    );
    expect(
      transport.calls.where((call) => call.startsWith('unsubscribe:')).length,
      1,
      reason: 'VALID_PLUGIN_OPERATION_CONTROL',
    );
  });

  test('system-cached advertisement still passes host verification before authority', () async {
    final platform = PluginBleFixturePlatform();
    UniversalBle.setInstance(platform);
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    await _loadMt80(manager);
    final transports = <_RecordingTransport>[];
    final discovery = UniversalBleDiscoveryService(
      watchSupportGate: () => true,
      pluginBleService: () => manager.bleService,
      scanDuration: const Duration(milliseconds: 60),
      transportFactory:
          ({
            required device,
            required stopScan,
            required requestLargeMtuNonAndroid,
            required lifecycleGate,
          }) {
            final transport = _RecordingTransport(
              device.deviceId,
              services: transports.isEmpty
                  ? const ['ffff', '0000a000-0000-1000-8000-00805f9b34fb']
                  : const ['ffff'],
            );
            transports.add(transport);
            return transport;
          },
    );
    addTearDown(discovery.dispose);
    final events = <Map<String, dynamic>>[];
    final eventSubscription = manager.emitStream.listen(events.add);
    addTearDown(eventSubscription.cancel);
    await discovery.initialize();
    platform.systemDevices.add(
      BleDevice(
        deviceId: 'AA:BB',
        name: 'BOOKOO MT80 9fccd820',
        services: const ['FFFF'],
      ),
    );
    final candidate = discovery.devices
        .map(
          (devices) => devices
              .where(
                (device) => device.deviceId.toLowerCase().endsWith(':aa:bb'),
              )
              .toList(),
        )
        .firstWhere((matches) => matches.isNotEmpty)
        .then((matches) => matches.single);
    final scan = discovery.scanForDevices();
    final device = await candidate.timeout(const Duration(seconds: 2));
    await scan.timeout(const Duration(seconds: 2));
    expect(
      device.deviceId,
      'plugin:$_mt80PluginId:grinder:aa:bb',
      reason: 'PLUGIN_CACHED_DEVICE_VERIFIED',
    );
    expect(
      device.implementation,
      DeviceImplementation.plugin,
      reason: 'PLUGIN_CACHED_DEVICE_VERIFIED',
    );
    final grinder = device as GrinderDevice;
    await expectLater(
      grinder.onConnect(),
      throwsA(isA<PluginBleException>()),
      reason: 'CACHED_HOST_VERIFICATION_A000_REJECTED',
    );
    await transports.first.disposed.future.timeout(const Duration(seconds: 2));
    await _waitFor(() => !manager.bleService.registry.isClaimed('AA:BB'));
    expect(
      events.where((event) => event['event'] == 'mt80Connected'),
      isEmpty,
      reason: 'CACHED_HOST_VERIFICATION_A000_REJECTED',
    );
    expect(
      transports.first.calls.where((call) => call != 'discoverServices'),
      isEmpty,
      reason: 'CACHED_HOST_VERIFICATION_A000_REJECTED',
    );

    final retry = grinder.onConnect();
    await _waitFor(
      () => events.any((event) => event['event'] == 'mt80Connected'),
    );
    await retry.timeout(const Duration(seconds: 2));
    expect(transports, hasLength(2));
    expect(
      transports[1].discoverServicesCalls,
      1,
      reason: 'PLUGIN_VERIFIED_INVENTORY_REUSED',
    );
    await grinder.disconnect();
  });

  test('delayed host verification outlives the plugin invocation timeout', () {
    fakeAsync((async) {
      final manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        deviceInvocationTimeout: const Duration(milliseconds: 200),
      );
      Object? loadError;
      _loadMt80(manager).then(
        (_) {},
        onError: (Object error) {
          loadError = error;
        },
      );
      async.elapse(const Duration(seconds: 1));
      expect(loadError, isNull, reason: 'the MT80 fixture must load');

      final blocker = Completer<void>();
      final transports = <_RecordingTransport>[];
      final evidence = BleAdvertisementEvidence(
        name: 'BOOKOO MT80 9fccd820',
        serviceUuids: const ['ffff'],
      );
      GrinderDevice? grinder;
      var settled = false;
      Object? outcome;
      manager.bleService
          .createCandidate(
            driver: manager.bleService.registry.decide(evidence).drivers.single,
            physicalId: 'AA:BB',
            evidence: evidence,
            admit: () => true,
            createTransport: () {
              final transport = _RecordingTransport(
                'AA:BB',
                services: const ['ffff'],
                discoveryBlocker: blocker,
              );
              transports.add(transport);
              return transport;
            },
          )
          .then((device) {
            grinder = device as GrinderDevice;
            return grinder!.onConnect();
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
      async.elapse(const Duration(milliseconds: 50));
      expect(grinder, isNotNull);
      expect(
        transports.single.discoverServicesCalls,
        1,
        reason: 'HOST_VERIFICATION_OUTLIVES_PLUGIN_TIMEOUT',
      );
      expect(settled, isFalse);

      async.elapse(const Duration(seconds: 1));
      expect(
        settled,
        isFalse,
        reason: 'HOST_VERIFICATION_OUTLIVES_PLUGIN_TIMEOUT',
      );
      expect(
        outcome,
        isNull,
        reason: 'HOST_VERIFICATION_OUTLIVES_PLUGIN_TIMEOUT',
      );

      blocker.complete();
      async.elapse(const Duration(seconds: 1));
      expect(
        settled,
        isTrue,
        reason: 'HOST_VERIFICATION_OUTLIVES_PLUGIN_TIMEOUT',
      );
      expect(
        outcome,
        isNull,
        reason: 'HOST_VERIFICATION_OUTLIVES_PLUGIN_TIMEOUT',
      );
      expect(
        transports.single.discoverServicesCalls,
        1,
        reason: 'PLUGIN_VERIFIED_INVENTORY_REUSED',
      );
      manager.dispose().ignore();
      async.elapse(const Duration(seconds: 2));
    });
  });
}
