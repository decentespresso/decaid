import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_result.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';

import '../helpers/plugin_ble_fixture.dart';
import '../plugins/plugin_manager_ble_test.dart'
    show bleSensorManifest, bleSensorSource;
import 'plugin_test_helpers.dart';

Future<File> _pluginStorageArchive(Directory root, String pluginId) async =>
    File('${root.path}/import.zip')..writeAsBytesSync(
      ZipEncoder().encode(
        Archive()
          ..addFile(
            ArchiveFile.string(
              'metadata.json',
              jsonEncode({'formatVersion': 1}),
            ),
          )
          ..addFile(
            ArchiveFile.string(
              'store.json',
              jsonEncode({
                'namespaces': {
                  pluginId: {'key': 'value'},
                },
                'ownership': [
                  {'pluginId': pluginId, 'namespace': pluginId},
                ],
              }),
            ),
          ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('occupied idle BLE binding defers plugin storage restoration', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    final root = await Directory.systemTemp.createTemp('ble-session-deferral-');
    addTearDown(() async {
      await manager.dispose();
      await root.delete(recursive: true);
    });
    const pluginId = 'ble.sensor';
    await manager.loadPlugin(
      id: pluginId,
      manifest: testManifest(
        pluginId,
        permissions: const {
          PluginPermissions.emit,
          PluginPermissions.transportBle,
          PluginPermissions.pluginStorage,
        },
        drivers: bleSensorManifest().drivers,
      ),
      settings: const {},
      jsCode: bleSensorSource,
    );
    final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
    final sensor = await manager.bleService.createCandidate(
      driver: manager.bleService.registry.decide(evidence).drivers.single,
      physicalId: 'AA:BB',
      evidence: evidence,
      admit: () => true,
      createTransport: () => PluginBleFixtureTransport('AA:BB'),
    ) as Sensor;
    await sensor.onConnect();
    expect(
      manager.hasLiveRestorationSession({pluginId}),
      isTrue,
      reason: 'BLE_SESSION_NOT_DEFERRED',
    );

    final store = FakeKeyValueStoreService();
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: store.namespaceIdentity,
    );
    await ownership.initialize();
    await ownership.registerExplicit(pluginId: pluginId, namespace: pluginId);
    final handler = DataExportHandler(
      sections: [
        KvStoreExportSection(
          store: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
      ],
      tempDirParent: root,
      pluginStorageRestoreSafe: () async => true,
      pluginStorageSessionActive: manager.hasLiveRestorationSession,
    );
    addTearDown(handler.dispose);

    final outcome = await handler.importFromZipFile(
      await _pluginStorageArchive(root, pluginId),
      ConflictStrategy.overwrite,
      extensionsAuthorized: true,
      authorizationRevalidator: () async => true,
    );

    expect(outcome.phase.status, DataTransferStatus.pending);
    expect(outcome.pendingImportId, isNotNull);
    expect(await store.get(namespace: pluginId, key: 'key'), isNull);
    await sensor.disconnect();
  });

  test('BLE registration without an occupied session does not defer', () async {
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    const pluginId = 'ble.sensor';
    await manager.loadPlugin(
      id: pluginId,
      manifest: bleSensorManifest(),
      settings: const {},
      jsCode: bleSensorSource,
    );
    final evidence = BleAdvertisementEvidence(serviceUuids: ['180f']);
    await manager.bleService.createCandidate(
      driver: manager.bleService.registry.decide(evidence).drivers.single,
      physicalId: 'AA:BB',
      evidence: evidence,
      admit: () => true,
      createTransport: () => PluginBleFixtureTransport('AA:BB'),
    );

    expect(
      manager.hasLiveRestorationSession({pluginId}),
      isFalse,
      reason: 'BLE_REGISTRATION_ONLY_DEFERRED',
    );
  });
}
