import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf_plus/shelf_plus.dart';

class _RaceStore implements KeyValueStoreService {
  final keysStarted = Completer<void>();
  final releaseKeys = Completer<void>();
  int setCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  List<String> get namespaces => const ['owned'];

  @override
  String namespaceIdentity(String namespace) => namespace.toLowerCase();

  @override
  Future<Map<String, Object>> getAll({String namespace = 'default'}) async => {
    'secret': 'EXPORT_LIVE_OWNERSHIP_DISCLOSURE',
  };

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async => key == 'secret' ? 'EXPORT_LIVE_OWNERSHIP_DISCLOSURE' : null;

  @override
  Future<List<String>> keys({String namespace = 'default'}) async {
    if (!keysStarted.isCompleted) keysStarted.complete();
    await releaseKeys.future;
    return const ['secret'];
  }

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
  }

  @override
  Future<bool> delete({
    String namespace = 'default',
    required String key,
  }) async => true;
}

class _DriftStore implements KeyValueStoreService {
  final readStarted = Completer<void>();
  final releaseRead = Completer<void>();
  int setCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  List<String> get namespaces => const ['drift'];

  @override
  String namespaceIdentity(String namespace) => namespace.toLowerCase();

  @override
  Future<Map<String, Object>> getAll({String namespace = 'default'}) async => {
    'secret': 'value',
  };

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async {
    if (!readStarted.isCompleted) readStarted.complete();
    await releaseRead.future;
    return key == 'secret' ? 'value' : null;
  }

  @override
  Future<List<String>> keys({String namespace = 'default'}) async => const [
    'secret',
  ];

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
  }

  @override
  Future<bool> delete({
    String namespace = 'default',
    required String key,
  }) async => true;
}

List<int> _zip(Map<String, dynamic> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, jsonEncode(entry.value)));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ownership drift aborts export without disclosure', () async {
    SharedPreferences.setMockInitialValues({});
    final store = _RaceStore();
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: store.namespaceIdentity,
      preferencesKey: 'fix4.race.ownership',
    );
    await ownership.initialize();
    final handler = DataExportHandler(
      sections: [
        KvStoreExportSection(
          store: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
      ],
    );
    final tempDir = await Directory.systemTemp.createTemp('fix4-race-');
    addTearDown(() => tempDir.delete(recursive: true));

    final export = handler.exportToZipFile(tempDir);
    await store.keysStarted.future;
    await ownership.registerExplicit(pluginId: 'owned', namespace: 'owned');
    store.releaseKeys.complete();

    await expectLater(
      export,
      throwsA(
        isA<DataExportException>().having(
          (error) => error.message,
          'reason: EXPORT_LIVE_OWNERSHIP_DISCLOSURE',
          contains('retry'),
        ),
      ),
    );
  });

  test(
    'unauthorized protected import does not consume pending capacity',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _RaceStore();
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: store.namespaceIdentity,
        preferencesKey: 'fix4.denied.ownership',
      );
      await ownership.initialize();
      await ownership.registerExplicit(pluginId: 'owned', namespace: 'owned');
      var sessionChecks = 0;
      var safetyChecks = 0;
      final handler = DataExportHandler(
        sections: [
          KvStoreExportSection(
            store: store,
            ownership: ownership,
            coordinator: StorageOperationCoordinator(),
          ),
        ],
        pluginStorageSessionActive: (_) {
          sessionChecks++;
          return true;
        },
        pluginStorageRestoreSafe: () async {
          safetyChecks++;
          return false;
        },
      );
      final tempDir = await Directory.systemTemp.createTemp('fix4-denied-');
      addTearDown(() => tempDir.delete(recursive: true));
      final archive = File('${tempDir.path}/import.zip')
        ..writeAsBytesSync(
          _zip({
            'metadata.json': {'formatVersion': 1},
            'store.json': {
              'namespaces': {
                'owned': {'secret': 'value'},
              },
            },
          }),
        );

      final outcome = await handler.importFromZipFile(
        archive,
        ConflictStrategy.skip,
        extensionsAuthorized: true,
        authorizationRevalidator: () async => false,
      );

      expect(
        outcome.pendingImportId,
        isNull,
        reason: 'REVALIDATOR_PRESENCE_AUTHORIZED',
      );
      expect(
        outcome.isFailed,
        isTrue,
        reason: 'REVALIDATOR_PRESENCE_AUTHORIZED',
      );
      expect(sessionChecks, 0, reason: 'REVALIDATOR_PRESENCE_AUTHORIZED');
      expect(safetyChecks, 0, reason: 'REVALIDATOR_PRESENCE_AUTHORIZED');
      await handler.pendingPumpSettled;
    },
  );

  test(
    'claim-only metadata cannot commit without live authorization',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _RaceStore();
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: store.namespaceIdentity,
        preferencesKey: 'fix4.claim-only.ownership',
      );
      await ownership.initialize();
      final handler = DataExportHandler(
        sections: [
          KvStoreExportSection(
            store: store,
            ownership: ownership,
            coordinator: StorageOperationCoordinator(),
          ),
        ],
      );
      final app = Router().plus;
      handler.addRoutes(app);
      final tokens = ProxyTokenService();
      tokens.registerToken(
        'revoked-claim-only-token',
        const ProxyCaller(
          id: 'api:revoked-claim-only',
          scopes: {ProxyTokenService.scopeExtensionsManage},
        ),
      );
      final revalidator = ExtensionManagementRevalidator(
        null,
        tokens,
        'revoked-claim-only-token',
        null,
      )..invalidate();
      final response = await app.call(
        Request(
          'POST',
          Uri.parse('http://localhost/api/v1/data/import'),
          context: {extensionManagementRevalidatorContextKey: revalidator},
          body: _zip({
            'metadata.json': {'formatVersion': 1},
            'store.json': {
              'namespaces': {
                'default': {'ordinary': 'value'},
              },
              'ownership': [
                {'pluginId': 'claim-only', 'namespace': 'claim-only'},
              ],
            },
          }),
        ),
      );
      await response.readAsString();
      expect(
        response.statusCode,
        207,
        reason: 'UNSELECTED_CLAIM_AUTHORIZED_MUTATION',
      );
      expect(
        ownership.records,
        isEmpty,
        reason: 'UNSELECTED_CLAIM_AUTHORIZED_MUTATION',
      );
      expect(store.setCalls, 0, reason: 'UNSELECTED_CLAIM_AUTHORIZED_MUTATION');
    },
  );

  test('ownership classification drift aborts before dispatch', () async {
    SharedPreferences.setMockInitialValues({});
    final store = _DriftStore();
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: store.namespaceIdentity,
      preferencesKey: 'fix4.classification-drift.ownership',
    );
    await ownership.initialize();
    final handler = DataExportHandler(
      sections: [
        KvStoreExportSection(
          store: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
      ],
    );
    final tempDir = await Directory.systemTemp.createTemp('fix4-drift-');
    addTearDown(() => tempDir.delete(recursive: true));
    final archive = File('${tempDir.path}/import.zip')
      ..writeAsBytesSync(
        _zip({
          'metadata.json': {'formatVersion': 1},
          'store.json': {
            'namespaces': {
              'drift': {'secret': 'value'},
            },
          },
        }),
      );

    final import = handler.importFromZipFile(
      archive,
      ConflictStrategy.overwrite,
    );
    await store.readStarted.future;
    await ownership.registerExplicit(pluginId: 'drift', namespace: 'drift');
    store.releaseRead.complete();
    final outcome = await import;

    expect(store.setCalls, 0, reason: 'OWNERSHIP_CLASSIFICATION_DRIFT');
    expect(outcome.isFailed, isTrue, reason: 'OWNERSHIP_CLASSIFICATION_DRIFT');
    expect(
      outcome.toJson().toString(),
      contains('ownership changed'),
      reason: 'OWNERSHIP_CLASSIFICATION_DRIFT',
    );
  });

  test(
    'ownership conflict response does not disclose existing plugin id',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _RaceStore();
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: store.namespaceIdentity,
        preferencesKey: 'fix4.conflict.ownership',
      );
      await ownership.initialize();
      await ownership.registerExplicit(pluginId: 'owned', namespace: 'owned');
      final handler = DataExportHandler(
        sections: [
          KvStoreExportSection(
            store: store,
            ownership: ownership,
            coordinator: StorageOperationCoordinator(),
          ),
        ],
      );
      final app = Router().plus;
      handler.addRoutes(app);
      final response = await app.call(
        Request(
          'POST',
          Uri.parse('http://localhost/api/v1/data/import'),
          body: _zip({
            'metadata.json': {'formatVersion': 1},
            'store.json': {
              'namespaces': {
                'owned': {'secret': 'value'},
              },
              'ownership': [
                {'pluginId': 'other', 'namespace': 'owned'},
              ],
            },
          }),
        ),
      );

      final body = await response.readAsString();
      expect(
        response.statusCode,
        400,
        reason: 'OWNERSHIP_CONFLICT_ID_DISCLOSURE',
      );
      expect(body, contains('Invalid backup archive'));
      expect(
        body,
        isNot(contains('owned')),
        reason: 'OWNERSHIP_CONFLICT_ID_DISCLOSURE',
      );
    },
  );
}
