import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/grinder_device.dart';
import 'package:reaprime/src/plugins/plugin_ble_matcher.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';

import '../helpers/plugin_ble_fixture.dart';
import 'plugin_test_helpers.dart';

const _pluginId = 'ble-cleanup-authority';

final _manifest = testManifest(
  _pluginId,
  permissions: const {PluginPermissions.emit, PluginPermissions.transportBle},
  drivers: [
    PluginDriverDeclaration(
      id: 'grinder',
      type: PluginDriverType.grinder,
      ble: PluginBleMatcher.fromJson({
        'serviceUuids': ['180f'],
      }),
      grinderCapabilities: {PluginGrinderCapability.startStop},
    ),
  ],
);

const _source =
    '''
function createPlugin(host) {
  return {
    id: '$_pluginId',
    async onLoad() {
      await host.devices.bindDriver('grinder', {
        create(device) {
          let context;
          return {
            async connect(session) {
              context = session;
              globalThis.ordinaryRead = () => context.gatt.read('180f', '2a19')
                .then(() => host.emit('ordinary', 'ok'))
                .catch(error => host.emit('ordinary', error.code));
              globalThis.ordinaryWrite = () => context.gatt.writeWithResponse(
                '180f', '2a19', 'AA==')
                .then(() => host.emit('ordinaryWrite', 'ok'))
                .catch(error => host.emit('ordinaryWrite', error.code));
              await session.publish({state: 'idle'});
            },
            async disconnect({gatt}) {
              await gatt.writeWithResponse('180f', '2a19', 'AA==');
            },
            async start() {
              await context.gatt.writeWithResponse('180f', '2a19', 'AQ==');
            },
            async stop(_payload, capability) {
              globalThis.releaseStop = null;
              globalThis.noCapability = () => context.gatt.writeWithResponse(
                '180f', '2a19', 'Aw==')
                .then(() => host.emit('noCapability', 'ok'))
                .catch(error => host.emit('noCapability', error.code));
              globalThis.wrongCapability = () => context.gatt.writeWithResponse(
                '180f', '2a19', 'BA==', 'wrong-capability')
                .then(() => host.emit('wrongCapability', 'ok'))
                .catch(error => host.emit('wrongCapability', error.code));
              host.emit('stopReady', 'ready');
              await new Promise(resolve => { globalThis.releaseStop = resolve; });
              await context.gatt.writeWithResponse('180f', '2a19', 'Ag==', capability);
            }
          };
        }
      });
    }
  };
}
''';

class _BlockingBleTransport extends PluginBleFixtureTransport {
  _BlockingBleTransport(super.physicalId);

  final writeStarted = Completer<void>();
  final writeCompletion = Completer<void>();

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await writeCompletion.future;
  }
}

void _evaluate(PluginManager manager, String source) {
  final js = manager.jsRealmOf(_pluginId);
  final result = js.evaluate(source);
  if (result.isError) {
    throw StateError('JS evaluation failed: ${result.stringResult}');
  }
  while (js.executePendingJob() > 0) {}
}

void main() {
  test('BLE stop GATT write uses its invocation cleanup authority', () async {
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    final transport = PluginBleFixtureTransport('AA:BB');
    addTearDown(manager.dispose);
    await manager.loadPlugin(
      id: _pluginId,
      manifest: _manifest,
      settings: const {},
      jsCode: _source,
    );
    final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
    final grinder = await manager.bleService.createCandidate(
      driver: manager.bleService.registry.decide(evidence).drivers.single,
      physicalId: 'AA:BB',
      evidence: evidence,
      admit: () => true,
      createTransport: () => transport,
    ) as GrinderDevice;
    await grinder.onConnect();

    final restoration = manager.admission.tryAcquireRestoration();
    expect(restoration.isAdmitted, isTrue);
    addTearDown(() => manager.admission.release(restoration.value!));

    await expectLater(
      grinder.start(),
      throwsA(
        isA<GrinderOperationException>().having(
          (error) => error.code,
          'code',
          'maintenance',
        ),
      ),
      reason: 'BLE_CLEANUP_AUTHORITY_WIDENED',
    );
    final stop = grinder.stop();
    final stopReady = manager.emitStream
        .where((event) => event['event'] == 'stopReady')
        .map((event) => event['payload'])
        .first;
    await stopReady.timeout(const Duration(seconds: 2));
    final noCapability = manager.emitStream
        .where((event) => event['event'] == 'noCapability')
        .map((event) => event['payload'])
        .first;
    final wrongCapability = manager.emitStream
        .where((event) => event['event'] == 'wrongCapability')
        .map((event) => event['payload'])
        .first;
    _evaluate(manager, 'globalThis.noCapability();');
    _evaluate(manager, 'globalThis.wrongCapability();');
    expect(
      await noCapability.timeout(const Duration(seconds: 2)),
      'maintenance',
    );
    expect(
      await wrongCapability.timeout(const Duration(seconds: 2)),
      'maintenance',
    );
    expect(
      transport.writes,
      isEmpty,
      reason: 'GATT_SAME_CONTEXT_CLEANUP_AUTHORITY_LEAK',
    );
    _evaluate(manager, 'globalThis.releaseStop();');
    await stop;
    expect(
      transport.writes,
      hasLength(1),
      reason: 'BLE_CLEANUP_AUTHORITY_MISSING',
    );

    final ordinary = manager.emitStream
        .where((event) => event['event'] == 'ordinary')
        .map((event) => event['payload']);
    _evaluate(manager, 'globalThis.ordinaryRead();');
    expect(
      await ordinary.first.timeout(const Duration(seconds: 2)),
      'maintenance',
      reason: 'BLE_CLEANUP_AUTHORITY_WIDENED',
    );
  });

  test('BLE caller result does not release a pending backend', () async {
    final admission = DeviceOperationAdmission();
    final manager = PluginManager(
      kvStore: FakeKeyValueStoreService(),
      admission: admission,
    );
    final transport = _BlockingBleTransport('AA:CC');
    addTearDown(manager.dispose);
    await manager.loadPlugin(
      id: _pluginId,
      manifest: _manifest,
      settings: const {},
      jsCode: _source,
    );
    final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
    final grinder = await manager.bleService.createCandidate(
      driver: manager.bleService.registry.decide(evidence).drivers.single,
      physicalId: 'AA:CC',
      evidence: evidence,
      admit: () => true,
      createTransport: () => transport,
    ) as GrinderDevice;
    try {
      await grinder.onConnect().timeout(const Duration(seconds: 2));
    } catch (error) {
      fail('connect failed: $error');
    }

    _evaluate(manager, 'globalThis.ordinaryWrite();');
    try {
      await transport.writeStarted.future.timeout(const Duration(seconds: 2));
    } catch (error) {
      fail('write did not start: $error');
    }
    final writeOutcome = manager.emitStream
        .where((event) => event['event'] == 'ordinaryWrite')
        .map((event) => event['payload'])
        .first
        .timeout(const Duration(seconds: 2));
    manager.bleService.revokeSessions();
    await writeOutcome;
    expect(
      admission.activeOperationCount,
      greaterThan(0),
      reason: 'BLE_CALLER_RESULT_RELEASED_BACKEND',
    );
    transport.writeCompletion.complete();
    for (var i = 0; i < 20 && admission.activeOperationCount != 0; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(admission.activeOperationCount, 0);
  });
}
