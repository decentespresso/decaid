import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a request cannot treat persisted ownership as ordinary before registry readiness', () async {
    SharedPreferences.setMockInitialValues({
      'startup.ownership': jsonEncode({
        'version': 1,
        'records': [
          {'pluginId': 'skale', 'namespace': 'skale'},
        ],
      }),
    });
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: (namespace) => namespace.toLowerCase(),
      preferencesKey: 'startup.ownership',
    );
    final store = FakeKeyValueStoreService();
    final app = Router().plus;
    KvStoreHandler(
      coordinator: StorageOperationCoordinator(),
      store: store,
      ownership: ownership,
    ).addRoutes(app);

    final response = await app.call(
      Request('GET', Uri.parse('http://localhost/api/v1/store/skale/key')),
    );

    expect(response.statusCode, 503);
    expect(await store.get(namespace: 'skale', key: 'key'), isNull);
  });

  test(
    'ownership readiness scans manifests without running plugin autoload',
    () async {
      final root = await Directory.systemTemp.createTemp('ownership-startup-');
      final pluginDir = Directory('${root.path}/plugins/startup.reaplugin')
        ..createSync(recursive: true);
      File('${pluginDir.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': 'startup.reaplugin',
          'author': 'Test',
          'name': 'Startup fixture',
          'description': 'Startup fixture',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': ['pluginStorage'],
          'settings': <String, dynamic>{},
          'api': <Object>[],
        }),
      );
      File('${pluginDir.path}/plugin.js').writeAsStringSync('');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path,
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        await root.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      addTearDown(loader.dispose);

      await loader.initializeOwnership();

      expect(loader.ownershipRegistry.isReady, isTrue);
      expect(
        loader.ownershipRegistry.ownerForNamespace('startup.reaplugin'),
        'startup.reaplugin',
      );
      expect(loader.isPluginLoaded('startup.reaplugin'), isFalse);
    },
  );

  test(
    'a corrupt ownership registry remains unavailable instead of empty',
    () async {
      SharedPreferences.setMockInitialValues({
        'startup.corrupt':
            '{"version":1,"records":[{"pluginId":"../bad","namespace":"bad"}]}',
      });
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: (namespace) => namespace.toLowerCase(),
        preferencesKey: 'startup.corrupt',
      );

      await expectLater(ownership.initialize(), throwsFormatException);
      expect(ownership.isReady, isFalse);
      expect(ownership.initializationError, isA<FormatException>());
    },
  );
}
