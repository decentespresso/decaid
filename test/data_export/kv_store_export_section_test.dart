import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_limits.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/util/incremental_json_parser.dart';

import 'streaming_test_helpers.dart';

class _BlockingKeysStore extends MockKvStore {
  @override
  List<String> get namespaces => ['default'];

  final keysStarted = Completer<void>();
  final releaseKeys = Completer<void>();
  final sink = CapturingJsonSink();

  @override
  Future<List<String>> keys({String namespace = 'default'}) async {
    if (!keysStarted.isCompleted) keysStarted.complete();
    await releaseKeys.future;
    return super.keys(namespace: namespace);
  }
}

class _BlockingPreferencesStore extends SharedPreferencesStorePlatform {
  _BlockingPreferencesStore(this.delegate);

  final SharedPreferencesStorePlatform delegate;
  final firstSetStarted = Completer<void>();
  final releaseFirstSet = Completer<void>();
  bool _blockNextSet = true;

  @override
  Future<bool> clear() => delegate.clear();

  @override
  Future<Map<String, Object>> getAll() => delegate.getAll();

  @override
  Future<bool> remove(String key) => delegate.remove(key);

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (_blockNextSet) {
      _blockNextSet = false;
      firstSetStarted.complete();
      await releaseFirstSet.future;
    }
    return delegate.setValue(valueType, key, value);
  }
}

class MockKvStore implements KeyValueStoreService {
  @override
  String namespaceIdentity(String namespace) => namespace;

  final Map<String, Map<String, Object>> boxes = {};
  final Map<String, int> keyRequests = {};

  @override
  Future<void> initialize() async {}

  @override
  List<String> get namespaces => boxes.keys.toList();

  @override
  Future<Map<String, Object>> getAll({String namespace = "default"}) async =>
      Map.of(boxes[namespace] ?? {});

  @override
  Future<Object?> get({
    String namespace = "default",
    required String key,
  }) async => boxes[namespace]?[key];

  @override
  Future<List<String>> keys({String namespace = "default"}) async {
    keyRequests.update(namespace, (count) => count + 1, ifAbsent: () => 1);
    return (boxes[namespace] ?? {}).keys.toList();
  }

  @override
  Future<void> set({
    String namespace = "default",
    required String key,
    required Object value,
  }) async {
    boxes.putIfAbsent(namespace, () => {})[key] = value;
  }

  @override
  Future<bool> delete({
    String namespace = "default",
    required String key,
  }) async {
    boxes[namespace]?.remove(key);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('KvStoreExportSection', () {
    test('exports namespaces and key/value pairs incrementally', () async {
      final store = MockKvStore();
      await store.set(namespace: 'default', key: 'a', value: 1);
      await store.set(namespace: 'default', key: 'b', value: {'nested': true});
      await store.set(namespace: 'plugins', key: 'p', value: 'x');
      await store.set(namespace: 'empty', key: 'k', value: 'v');
      await store.delete(namespace: 'empty', key: 'k');

      final section = KvStoreExportSection(
        store: store,
        coordinator: StorageOperationCoordinator(),
      );

      final sink = CapturingJsonSink();
      await section.exportJson(sink);

      final decoded = jsonDecode(sink.json) as Map<String, dynamic>;
      final namespaces = decoded['namespaces'] as Map<String, dynamic>;
      expect(namespaces.keys.toSet(), {'default', 'plugins', 'empty'});
      expect(namespaces['default'], {
        'a': 1,
        'b': {'nested': true},
      });
      expect(namespaces['plugins'], {'p': 'x'});
      expect(store.keyRequests, {'default': 1, 'plugins': 1, 'empty': 1});
    });

    test(
      'cold-start export discovers explicitly owned plugin storage',
      () async {
        final dir = await Directory.systemTemp.createTemp('kv_plugin_export');
        addTearDown(() async {
          await Hive.close();
          await dir.delete(recursive: true);
        });
        Hive.init(dir.path);
        final restStore = HiveStoreService(defaultNamespace: 'kvStore');
        final pluginStore = HiveStoreService(defaultNamespace: 'plugins');
        await restStore.initialize();
        await pluginStore.initialize();
        await pluginStore.set(
          namespace: 'Skale',
          key: 'devices',
          value: {
            'one': {'squareButtonShot': false, 'usbPower': true},
            'two': {'squareButtonShot': true, 'usbPower': false},
          },
        );
        SharedPreferences.setMockInitialValues({});
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: pluginStore.namespaceIdentity,
          preferencesKey: 'kv.plugin.ownership',
        );
        await ownership.initialize();
        await ownership.registerExplicit(pluginId: 'Skale', namespace: 'Skale');

        final sink = CapturingJsonSink();
        await KvStoreExportSection(
          store: restStore,
          pluginStore: pluginStore,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ).exportJson(sink);

        final decoded = jsonDecode(sink.json) as Map<String, dynamic>;
        expect(decoded['namespaces'], {
          'kvStore': {},
          'skale': {
            'devices': {
              'one': {'squareButtonShot': false, 'usbPower': true},
              'two': {'squareButtonShot': true, 'usbPower': false},
            },
          },
        });
        expect(decoded['ownership'], [
          {'pluginId': 'Skale', 'namespace': 'skale'},
        ]);
      },
    );

    test(
      'captures ownership before an awaited ordinary namespace read',
      () async {
        final rest = _BlockingKeysStore();
        final plugins = MockKvStore();
        await plugins.set(namespace: 'owned', key: 'secret', value: 'value');
        SharedPreferences.setMockInitialValues({});
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: (namespace) => namespace.toLowerCase(),
          preferencesKey: 'kv.snapshot.ownership',
        );
        await ownership.initialize();
        final export = KvStoreExportSection(
          store: rest,
          pluginStore: plugins,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        );

        final output = export.exportJson(rest.sink);
        await rest.keysStarted.future;
        await ownership.registerExplicit(pluginId: 'owned', namespace: 'owned');
        rest.releaseKeys.complete();
        await output;

        final decoded = jsonDecode(rest.sink.json) as Map<String, dynamic>;
        expect(decoded['namespaces'], {'default': {}});
        expect(decoded, isNot(contains('secret')));
        expect(decoded['ownership'], isNull);
      },
    );

    test('RESTORED_NAMESPACE_MISSING_FROM_EXPORT: canonical-only Hive namespace exports once', () async {
      final dir = await Directory.systemTemp.createTemp('kv_canonical_export');
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      Hive.init(dir.path);
      final store = HiveStoreService(defaultNamespace: 'kvStore');
      await store.initialize();
      await store.setForCanonicalIdentity('ordinary', 'canonical', 'value');

      final section = KvStoreExportSection(
        store: store,
        coordinator: StorageOperationCoordinator(),
      );
      final canonicalSink = CapturingJsonSink();
      await section.exportJson(canonicalSink);
      final canonicalExport =
          jsonDecode(canonicalSink.json) as Map<String, dynamic>;
      expect(canonicalExport['namespaces'], {
        'kvStore': {},
        'ordinary': {'canonical': 'value'},
      });

      await store.set(namespace: 'Ordinary', key: 'alias', value: 'value');
      final aliasedSink = CapturingJsonSink();
      await section.exportJson(aliasedSink);
      final aliasedExport =
          jsonDecode(aliasedSink.json) as Map<String, dynamic>;
      final namespaces = aliasedExport['namespaces'] as Map<String, dynamic>;
      expect(
        namespaces.keys.where((key) => key.toLowerCase() == 'ordinary'),
        hasLength(1),
      );
      expect(namespaces['Ordinary'], {'canonical': 'value', 'alias': 'value'});
    });

    test('real Hive preserves a case-sensitive plugin namespace across export and restore', () async {
      final sourceDir = await Directory.systemTemp.createTemp('kv_case_source');
      final destinationDir = await Directory.systemTemp.createTemp(
        'kv_case_destination',
      );
      addTearDown(() async {
        await Hive.close();
        await sourceDir.delete(recursive: true);
        await destinationDir.delete(recursive: true);
      });
      Hive.init(sourceDir.path);
      final sourceRest = HiveStoreService(defaultNamespace: 'kvStore');
      final sourcePlugins = HiveStoreService(defaultNamespace: 'plugins');
      await sourceRest.initialize();
      await sourcePlugins.initialize();
      await sourcePlugins.set(
        namespace: 'Default',
        key: 'native',
        value: 'value',
      );
      SharedPreferences.setMockInitialValues({});
      final sourceOwnership = PluginStorageOwnershipRegistry(
        namespaceIdentity: sourcePlugins.namespaceIdentity,
        preferencesKey: 'kv.case.ownership',
      );
      await sourceOwnership.initialize();
      await sourceOwnership.registerExplicit(
        pluginId: 'Default',
        namespace: 'default',
      );
      final sink = CapturingJsonSink();
      await KvStoreExportSection(
        store: sourceRest,
        pluginStore: sourcePlugins,
        ownership: sourceOwnership,
        coordinator: StorageOperationCoordinator(),
      ).exportJson(sink);
      final exported = jsonDecode(sink.json) as Map<String, dynamic>;
      expect(exported['namespaces'], {
        'kvStore': {},
        'default': {'native': 'value'},
      });

      await Hive.close();
      Hive.init(destinationDir.path);
      final destinationRest = HiveStoreService(defaultNamespace: 'kvStore');
      final destinationPlugins = HiveStoreService(defaultNamespace: 'plugins');
      await destinationRest.initialize();
      await destinationPlugins.initialize();
      final destinationOwnership = PluginStorageOwnershipRegistry(
        namespaceIdentity: destinationPlugins.namespaceIdentity,
        preferencesKey: 'kv.case.restore.ownership',
      );
      await destinationOwnership.initialize();
      final result = await importSectionJson(
        KvStoreExportSection(
          store: destinationRest,
          pluginStore: destinationPlugins,
          ownership: destinationOwnership,
          coordinator: StorageOperationCoordinator(),
        ),
        sink.json,
        ConflictStrategy.overwrite,
      );
      expect(result.imported, 1);
      expect(
        await destinationPlugins.get(namespace: 'Default', key: 'native'),
        'value',
      );
      expect(
        await destinationRest.get(namespace: 'default', key: 'native'),
        isNull,
      );
    });

    test(
      'validation is pure and does not register archive ownership',
      () async {
        SharedPreferences.setMockInitialValues({});
        final registry = PluginStorageOwnershipRegistry(
          namespaceIdentity: (namespace) => namespace.toLowerCase(),
          preferencesKey: 'kv.validation.pure',
        );
        await registry.initialize();
        final section = KvStoreExportSection(
          store: MockKvStore(),
          ownership: registry,
          coordinator: StorageOperationCoordinator(),
        );

        await section.validateJson(
          StringJsonInput(
            '{"namespaces":{"skale":{"k":true}},"ownership":[{"pluginId":"skale","namespace":"skale"}]}',
          ),
        );

        expect(registry.ownerForNamespace('skale'), isNull);
      },
    );

    test(
      'imports ownership before a plugin is installed and re-exports it',
      () async {
        SharedPreferences.setMockInitialValues({});
        final destination = MockKvStore();
        final registry = PluginStorageOwnershipRegistry(
          namespaceIdentity: (namespace) => namespace.toLowerCase(),
          preferencesKey: 'kv.restore.ownership',
        );
        await registry.initialize();
        final result = await importSectionJson(
          KvStoreExportSection(
            store: destination,
            pluginStore: destination,
            ownership: registry,
            coordinator: StorageOperationCoordinator(),
          ),
          jsonEncode({
            'namespaces': {
              'skale': {
                'devices': {
                  'one': {'squareButtonShot': false, 'usbPower': false},
                },
              },
            },
            'ownership': [
              {'pluginId': 'skale', 'namespace': 'skale'},
            ],
          }),
          ConflictStrategy.overwrite,
        );

        expect(result.imported, 1);
        expect(registry.ownerForNamespace('SKALE'), 'skale');
        final restarted = PluginStorageOwnershipRegistry(
          namespaceIdentity: (namespace) => namespace.toLowerCase(),
          preferencesKey: 'kv.restore.ownership',
        );
        await restarted.initialize();
        expect(restarted.ownerForNamespace('skale'), 'skale');
        expect(destination.boxes['skale']?['devices'], {
          'one': {'squareButtonShot': false, 'usbPower': false},
        });
      },
    );

    test('legacy default namespace remains ordinary REST storage', () async {
      SharedPreferences.setMockInitialValues({});
      final rest = MockKvStore();
      final plugins = MockKvStore();
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: (namespace) => namespace.toLowerCase(),
        preferencesKey: 'kv.default.ownership',
      );
      await ownership.initialize();
      final result = await importSectionJson(
        KvStoreExportSection(
          store: rest,
          pluginStore: plugins,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
        '{"namespaces":{"default":{"setting":false}},"ownership":[{"pluginId":"default","namespace":"default"}]}',
        ConflictStrategy.overwrite,
      );

      expect(result.imported, 1);
      expect(rest.boxes['default']?['setting'], false);
      expect(plugins.boxes, isEmpty);
    });

    test('owned plugin default namespace uses the plugin store', () async {
      SharedPreferences.setMockInitialValues({});
      final rest = MockKvStore();
      final plugins = MockKvStore();
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: (namespace) =>
            namespace.toLowerCase() == 'default' ? 'plugins' : namespace,
        preferencesKey: 'kv.plugin.default.ownership',
      );
      await ownership.initialize();
      await ownership.registerExplicit(
        pluginId: 'default',
        namespace: 'default',
      );
      final result = await importSectionJson(
        KvStoreExportSection(
          store: rest,
          pluginStore: plugins,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
        '{"namespaces":{"plugins":{"setting":false}}}',
        ConflictStrategy.overwrite,
      );

      expect(result.imported, 1);
      expect(rest.boxes, isEmpty);
      expect(plugins.boxes['plugins']?['setting'], false);
    });

    test(
      'cancellation during authorization cannot land a write cleanly',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = MockKvStore();
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: store.namespaceIdentity,
          preferencesKey: 'kv.cancel.authorization.ownership',
        );
        await ownership.initialize();
        await ownership.registerExplicit(
          pluginId: 'plugin',
          namespace: 'plugin',
        );
        final authorizationReached = Completer<void>();
        final releaseAuthorization = Completer<void>();
        var authorizationCalls = 0;
        var cancelled = false;
        final section = KvStoreExportSection(
          store: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        );

        final resultFuture = runZoned(
          () => section.importJson(
            StringJsonInput('{"namespaces":{"plugin":{"k":"v"}}}'),
            ConflictStrategy.overwrite,
          ),
          zoneValues: {
            kvStoreExtensionAuthorizationZoneKey: true,
            kvStoreCurrentAuthorizationZoneKey: () async {
              authorizationCalls++;
              if (authorizationCalls == 3) {
                authorizationReached.complete();
                await releaseAuthorization.future;
              }
              return true;
            },
            kvStoreExecutionGuardZoneKey: () async => !cancelled,
          },
        );

        await authorizationReached.future;
        cancelled = true;
        releaseAuthorization.complete();
        final result = await resultFuture;
        expect(result.imported, 0);
        expect(result.errors, isNotEmpty);
        expect(
          store.boxes['plugin']?['k'],
          isNull,
          reason: 'CANCEL_REPORTED_CLEAN_BUT_WRITE_LANDED',
        );
      },
    );

    test('a held restoration lease is reused by direct KV restore', () async {
      SharedPreferences.setMockInitialValues({});
      final admission = DeviceOperationAdmission();
      final lease = admission.tryAcquireRestoration().value!;
      addTearDown(() => admission.release(lease));
      final store = MockKvStore();
      final section = KvStoreExportSection(
        store: store,
        admission: admission,
        coordinator: StorageOperationCoordinator(),
      );

      final result = await runZoned(
        () => section.importJson(
          StringJsonInput('{"namespaces":{"plugin":{"k":"v"}}}'),
          ConflictStrategy.overwrite,
        ),
        zoneValues: {kvStoreRestorationLeaseZoneKey: lease},
      );

      expect(result.imported, 1);
      expect(store.boxes['plugin']?['k'], 'v');
    });

    test('round trips a key at the encoded byte limit', () async {
      const limits = DataTransferLimits(maxKeyBytes: 14);
      final source = MockKvStore();
      await source.set(key: '123456789012', value: 'ok');
      final section = KvStoreExportSection(
        store: source,
        limits: limits,
        coordinator: StorageOperationCoordinator(),
      );
      final sink = CapturingJsonSink();

      await section.exportJson(sink);

      final destination = MockKvStore();
      final result = await importSectionJson(
        KvStoreExportSection(
          store: destination,
          limits: limits,
          coordinator: StorageOperationCoordinator(),
        ),
        sink.json,
        ConflictStrategy.skip,
        limits: limits,
      );
      expect(result.imported, 1);
      expect(destination.boxes['default']?['123456789012'], 'ok');
    });

    test('rejects a key beyond the encoded byte limit during export', () async {
      const limits = DataTransferLimits(maxKeyBytes: 14);
      final store = MockKvStore();
      await store.set(key: '1234567890123', value: 'too long');
      final section = KvStoreExportSection(
        store: store,
        limits: limits,
        coordinator: StorageOperationCoordinator(),
      );

      await expectLater(
        section.exportJson(CapturingJsonSink()),
        throwsA(isA<StateError>()),
      );
    });

    test('rejects an oversized nested map key during export', () async {
      const limits = DataTransferLimits(maxKeyBytes: 14);
      final store = MockKvStore();
      await store.set(key: 'ok', value: {'1234567890123': 1});
      final section = KvStoreExportSection(
        store: store,
        limits: limits,
        coordinator: StorageOperationCoordinator(),
      );

      await expectLater(
        section.exportJson(CapturingJsonSink()),
        throwsA(isA<JsonStreamFormatException>()),
      );
    });

    test(
      'counts non-BMP key bytes consistently across export and import',
      () async {
        const limits = DataTransferLimits(maxKeyBytes: 14);
        final source = MockKvStore();
        await source.set(key: '😀😀😀', value: 'ok');
        final section = KvStoreExportSection(
          store: source,
          limits: limits,
          coordinator: StorageOperationCoordinator(),
        );
        final sink = CapturingJsonSink();

        await section.exportJson(sink);

        final destination = MockKvStore();
        final result = await importSectionJson(
          KvStoreExportSection(
            store: destination,
            limits: limits,
            coordinator: StorageOperationCoordinator(),
          ),
          sink.json,
          ConflictStrategy.skip,
          limits: limits,
        );
        expect(result.imported, 1);
        expect(destination.boxes['default']?['😀😀😀'], 'ok');
      },
    );

    test('imports key/value pairs at depth 3 with skip semantics', () async {
      final store = MockKvStore();
      await store.set(namespace: 'default', key: 'existing', value: 1);
      final section = KvStoreExportSection(
        store: store,
        coordinator: StorageOperationCoordinator(),
      );
      final result = await importSectionJson(
        section,
        jsonEncode({
          'namespaces': {
            'default': {'existing': 1, 'new': 2},
            'plugins': {'setting': 'on'},
          },
        }),
        ConflictStrategy.skip,
      );
      expect(result.imported, 2);
      expect(result.skipped, 1);
      expect(store.boxes['default']!['new'], 2);
      expect(store.boxes['plugins']!['setting'], 'on');
    });

    test('skips a key Hive cannot store and imports the rest', () async {
      final store = MockKvStore();
      final section = KvStoreExportSection(
        store: store,
        coordinator: StorageOperationCoordinator(),
      );
      final tooLong = '\u20ac' * 100; // 100 code units, 300 UTF-8 bytes
      final result = await importSectionJson(
        section,
        jsonEncode({
          'namespaces': {
            'plugins': {tooLong: 1, 'ok': 2},
          },
        }),
        ConflictStrategy.overwrite,
      );
      expect(result.imported, 1);
      expect(result.errors, hasLength(1));
      expect(store.boxes['plugins'], {'ok': 2});
    });

    test('rejects malformed payloads without importing', () async {
      final store = MockKvStore();
      final section = KvStoreExportSection(
        store: store,
        coordinator: StorageOperationCoordinator(),
      );
      await expectLater(
        importSectionJson(
          section,
          '{"namespaces": {"a": {"k":',
          ConflictStrategy.skip,
        ),
        throwsA(isA<JsonStreamFormatException>()),
      );
      expect(store.boxes, isEmpty);
    });

    for (final invalidJson in [
      '{}',
      '{"namespaces": false}',
      '{"namespaces": tru}',
    ]) {
      test('rejects $invalidJson without importing', () async {
        final store = MockKvStore();
        final section = KvStoreExportSection(
          store: store,
          coordinator: StorageOperationCoordinator(),
        );

        await expectLater(
          importSectionJson(section, invalidJson, ConflictStrategy.skip),
          throwsA(isA<JsonStreamFormatException>()),
        );
        expect(store.boxes, isEmpty);
      });
    }

    test('accepts empty namespace objects', () async {
      final store = MockKvStore();
      final section = KvStoreExportSection(
        store: store,
        coordinator: StorageOperationCoordinator(),
      );

      final result = await importSectionJson(
        section,
        '{"namespaces":{"empty":{}}}',
        ConflictStrategy.skip,
      );

      expect(result.errors, isEmpty);
      expect(store.boxes, isEmpty);
    });

    group('maintenance boundary', () {
      const limits = StorageOperationLimits(
        operationTimeout: Duration(milliseconds: 50),
      );
      final unresolved = throwsA(
        isA<StorageOperationException>().having(
          (e) => e.code,
          'code',
          StorageErrorCode.unresolvedWrites,
        ),
      );
      final backup = jsonEncode({
        'namespaces': {
          'plugin.a': {'k': 'restored'},
        },
      });

      test('RELOAD_FAILURE_DISCARDED_COMMITTED_STORAGE: committed storage survives reload failure', () async {
        final store = MockKvStore();
        SharedPreferences.setMockInitialValues({});
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: store.namespaceIdentity,
          preferencesKey: 'kv.reload.failure.ownership',
        );
        await ownership.initialize();
        await ownership.registerExplicit(
          pluginId: 'plugin.a',
          namespace: 'plugin.a',
        );
        final section = KvStoreExportSection(
          store: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
          runtimeMaintenance:
              <T>(
                Set<String> _,
                Future<T> Function() action, {
                Future<bool> Function(String pluginId)? reloadEligibility,
                Future<bool> Function()? safetyCheck,
                Future<bool> Function()? preRetirementRevalidation,
                void Function(T value)? onActionCommitted,
                RestorationLease? restorationLease,
              }) async {
                final value = await action();
                onActionCommitted?.call(value);
                throw StateError('reload failed');
              },
        );

        final result = await importSectionJson(
          section,
          backup,
          ConflictStrategy.overwrite,
        );

        expect(
          result.imported,
          1,
          reason: 'RELOAD_FAILURE_DISCARDED_COMMITTED_STORAGE',
        );
        expect(
          result.errors,
          contains(contains('reload failed')),
          reason: 'RELOAD_FAILURE_DISCARDED_COMMITTED_STORAGE',
        );
        expect(
          store.boxes['plugin.a']?['k'],
          'restored',
          reason: 'RELOAD_FAILURE_DISCARDED_COMMITTED_STORAGE',
        );
      });

      test('ORDINARY_IMPORT_BLOCKED_BY_DEVICE_SAFETY: ordinary import ignores device safety', () async {
        final store = MockKvStore();
        var safetyChecks = 0;
        final section = KvStoreExportSection(
          store: store,
          coordinator: StorageOperationCoordinator(limits: limits),
        );

        final result = await runZoned(
          () => importSectionJson(
            section,
            '{"namespaces":{"ordinary":{"k":"restored"}}}',
            ConflictStrategy.overwrite,
          ),
          zoneValues: {
            kvStoreRestoreSafetyZoneKey: () async {
              safetyChecks++;
              return false;
            },
          },
        );

        expect(result.imported, 1);
        expect(store.boxes['ordinary']?['k'], 'restored');
        expect(safetyChecks, 0);
      });

      test(
        'protected import remains refused when device safety is false',
        () async {
          final store = MockKvStore();
          SharedPreferences.setMockInitialValues({});
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'kv.unsafe.protected',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'protected.plugin',
            namespace: 'protected.plugin',
          );
          final section = KvStoreExportSection(
            store: store,
            ownership: ownership,
            coordinator: StorageOperationCoordinator(limits: limits),
          );

          await expectLater(
            runZoned(
              () => importSectionJson(
                section,
                '{"namespaces":{"protected.plugin":{"k":"refused"}},'
                '"ownership":[{"pluginId":"protected.plugin",'
                '"namespace":"protected.plugin"}]}',
                ConflictStrategy.overwrite,
              ),
              zoneValues: {kvStoreRestoreSafetyZoneKey: () async => false},
            ),
            throwsA(
              isA<StorageOperationException>().having(
                (error) => error.code,
                'code',
                StorageErrorCode.maintenance,
              ),
            ),
          );
          expect(store.boxes, isEmpty);
        },
      );

      test('restore waits for an outstanding plugin write', () async {
        final store = MockKvStore();
        final coordinator = StorageOperationCoordinator(limits: limits);
        final gate = Completer<void>();
        final write = coordinator.write('plugin.a', 'k', () async {
          await gate.future;
          await store.set(namespace: 'plugin.a', key: 'k', value: 'plugin');
        });
        final section = KvStoreExportSection(
          store: store,
          coordinator: coordinator,
        );

        final restore = importSectionJson(
          section,
          backup,
          ConflictStrategy.overwrite,
        );
        await pumpEventQueue();
        gate.complete();
        await write;
        final result = await restore;

        expect(result.imported, 1);
        expect(result.errors, isEmpty);
        expect(store.boxes['plugin.a']!['k'], 'restored');
      });

      test('restore refuses an unresolved quarantined write', () async {
        final store = MockKvStore();
        final coordinator = StorageOperationCoordinator(limits: limits);
        final gate = Completer<void>();
        final settled = Completer<void>();
        await expectLater(
          coordinator.write('plugin.a', 'k', () async {
            await gate.future;
            await store.set(namespace: 'plugin.a', key: 'k', value: 'late');
            settled.complete();
          }),
          throwsA(isA<StorageOperationException>()),
        );
        expect(coordinator.isQuarantined('plugin.a', 'k'), isTrue);
        final section = KvStoreExportSection(
          store: store,
          coordinator: coordinator,
        );

        await expectLater(
          importSectionJson(section, backup, ConflictStrategy.overwrite),
          unresolved,
        );
        expect(store.boxes['plugin.a'], isNull);
        expect(coordinator.isQuarantined('plugin.a', 'k'), isTrue);

        gate.complete();
        await settled.future;
        await pumpEventQueue();
        expect(coordinator.isQuarantined('plugin.a', 'k'), isFalse);
        final retry = await importSectionJson(
          section,
          backup,
          ConflictStrategy.overwrite,
        );
        expect(retry.imported, 1);
        expect(store.boxes['plugin.a']!['k'], 'restored');
      });

      test('another name for a Hive box cannot bypass quarantine', () async {
        final dir = await Directory.systemTemp.createTemp('kv_restore_alias');
        addTearDown(() async {
          await Hive.close();
          await dir.delete(recursive: true);
        });
        Hive.init(dir.path);
        final store = HiveStoreService(defaultNamespace: 'kvStore');
        await store.initialize();
        final coordinator = StorageOperationCoordinator(limits: limits);
        final gates = [Completer<void>(), Completer<void>()];
        for (final (i, namespace) in [
          'visualizer.reaplugin',
          'kvStore',
        ].indexed) {
          await expectLater(
            coordinator.write(
              store.namespaceIdentity(namespace),
              'k',
              () => gates[i].future,
            ),
            throwsA(isA<StorageOperationException>()),
          );
        }
        final section = KvStoreExportSection(
          store: store,
          coordinator: coordinator,
        );

        for (final namespace in [
          'Visualizer.Reaplugin',
          'default',
          'KVSTORE',
        ]) {
          await expectLater(
            importSectionJson(
              section,
              jsonEncode({
                'namespaces': {
                  namespace: {'k': 'restored'},
                },
              }),
              ConflictStrategy.overwrite,
            ),
            unresolved,
            reason: namespace,
          );
        }
        expect(await store.keys(namespace: 'visualizer.reaplugin'), isEmpty);
        expect(await store.keys(), isEmpty);
        for (final gate in gates) {
          gate.complete();
        }
      });

      test('plugin access is refused while restore runs', () async {
        final store = _BlockingKvStore();
        final coordinator = StorageOperationCoordinator(limits: limits);
        final section = KvStoreExportSection(
          store: store,
          coordinator: coordinator,
        );

        final restore = importSectionJson(
          section,
          backup,
          ConflictStrategy.overwrite,
        );
        await store.setStarted.future;
        await expectLater(
          coordinator.write('plugin.a', 'k', () async {}),
          throwsA(
            isA<StorageOperationException>().having(
              (e) => e.code,
              'code',
              StorageErrorCode.maintenance,
            ),
          ),
        );
        expect(
          await coordinator.read('other', 'k', () async => 'free'),
          'free',
        );
        store.release.complete();
        expect((await restore).imported, 1);
        await coordinator.write('plugin.a', 'k', () async {});
      });

      test('queued ownership commit rechecks authorization immediately before persistence', () async {
        const preferenceKey = 'ownership.queue.guard';
        const c9FaultStaleRevalidation =
            String.fromEnvironment('C9_FAULT_STALE_REVALIDATION') == '1';
        SharedPreferences.setMockInitialValues({});
        final delegate = SharedPreferencesStorePlatform.instance;
        final backend = _BlockingPreferencesStore(delegate);
        SharedPreferencesStorePlatform.instance = backend;
        SharedPreferences.resetStatic();
        addTearDown(() {
          SharedPreferencesStorePlatform.instance = delegate;
          SharedPreferences.resetStatic();
        });
        final registry = PluginStorageOwnershipRegistry(
          namespaceIdentity: (namespace) => namespace.toLowerCase(),
          preferencesKey: preferenceKey,
        );
        await registry.initialize();
        final first = registry.commitExplicit([
          const PluginStorageOwnershipRecord(
            pluginId: 'first',
            namespace: 'first',
          ),
        ]);
        await backend.firstSetStarted.future;

        final ordinaryStore = MockKvStore();
        final ordinarySection = KvStoreExportSection(
          store: ordinaryStore,
          coordinator: StorageOperationCoordinator(),
        );
        final ordinary = await runZoned(
          () => importSectionJson(
            ordinarySection,
            '{"namespaces":{"ordinary":{"k":"allowed"}}}',
            ConflictStrategy.overwrite,
          ),
          zoneValues: {kvStoreCurrentAuthorizationZoneKey: () async => false},
        );
        expect(ordinary.imported, 1);
        expect(ordinaryStore.boxes['ordinary']?['k'], 'allowed');

        var authorized = true;
        final capturedAuthorization = authorized;
        final pluginStore = MockKvStore();
        final section = KvStoreExportSection(
          store: MockKvStore(),
          pluginStore: pluginStore,
          ownership: registry,
          coordinator: StorageOperationCoordinator(),
        );
        final second = runZoned(
          () => importSectionJson(
            section,
            '{"namespaces":{"second":{"setting":"restored"}},'
            '"ownership":[{"pluginId":"second","namespace":"second"}]}',
            ConflictStrategy.overwrite,
          ),
          zoneValues: {
            kvStoreCurrentAuthorizationZoneKey: () async =>
                c9FaultStaleRevalidation ? capturedAuthorization : authorized,
          },
        );
        authorized = false;
        backend.releaseFirstSet.complete();
        await first;
        await expectLater(
          second,
          throwsA(
            isA<StorageOperationException>().having(
              (error) => error.code,
              'code',
              StorageErrorCode.maintenance,
            ),
          ),
          reason: 'REVOKED_OWNERSHIP_COMMIT: queued protected import must refuse after revocation',
        );
        final preferences = await SharedPreferences.getInstance();
        final persisted = preferences.getString(preferenceKey);
        expect(persisted, isNotNull);
        expect(jsonDecode(persisted!)['records'], [
          {'pluginId': 'first', 'namespace': 'first'},
        ]);
        expect(registry.ownerForNamespace('second'), isNull);
        expect(pluginStore.boxes, isEmpty);
      });

      test(
        'revocation during publication wait prevents ownership persistence',
        () async {
          const preferenceKey = 'ownership.publication.revocation';
          SharedPreferences.setMockInitialValues({});
          final coordinator = StorageOperationCoordinator();
          final activeStarted = Completer<void>();
          final releaseActive = Completer<void>();
          final active = coordinator.read('second', 'held', () async {
            activeStarted.complete();
            await releaseActive.future;
            return null;
          });
          await activeStarted.future;

          final registry = PluginStorageOwnershipRegistry(
            namespaceIdentity: (namespace) => namespace.toLowerCase(),
            preferencesKey: preferenceKey,
            serializePublication: coordinator.serializePublication,
          );
          await registry.initialize();
          final recordsBefore = registry.records;
          var authorized = true;
          var guardCalls = 0;
          final firstGuardPassed = Completer<void>();
          final section = KvStoreExportSection(
            store: MockKvStore(),
            ownership: registry,
            coordinator: coordinator,
          );
          final restore = runZoned(
            () => section.importJson(
              StringJsonInput(
                '{"namespaces":{},"ownership":[{"pluginId":"second",'
                '"namespace":"second"}]}',
              ),
              ConflictStrategy.overwrite,
            ),
            zoneValues: {
              kvStoreCurrentAuthorizationZoneKey: () async {
                guardCalls++;
                if (guardCalls == 1) firstGuardPassed.complete();
                return authorized;
              },
            },
          );
          await firstGuardPassed.future;

          while (true) {
            try {
              await coordinator.read('second', 'probe', () async => null);
            } on StorageOperationException catch (error) {
              if (error.code == StorageErrorCode.maintenance) break;
              rethrow;
            }
            await Future<void>.value();
          }
          authorized = false;
          releaseActive.complete();
          await active;

          await expectLater(
            restore,
            throwsA(
              isA<StorageOperationException>().having(
                (error) => error.code,
                'code',
                StorageErrorCode.maintenance,
              ),
            ),
            reason: 'OWNERSHIP_PERSISTED_AFTER_REVOCATION',
          );
          expect(
            registry.ownerForCanonicalNamespace('second'),
            isNull,
            reason: 'OWNERSHIP_PERSISTED_AFTER_REVOCATION',
          );
          expect(
            registry.records,
            recordsBefore,
            reason: 'OWNERSHIP_PERSISTED_AFTER_REVOCATION',
          );
          final preferences = await SharedPreferences.getInstance();
          expect(
            preferences.getString(preferenceKey),
            isNull,
            reason: 'OWNERSHIP_PERSISTED_AFTER_REVOCATION',
          );
        },
      );

      test(
        'valid ownership publication performs exactly one mutation',
        () async {
          const preferenceKey = 'ownership.publication.valid';
          SharedPreferences.setMockInitialValues({});
          final delegate = SharedPreferencesStorePlatform.instance;
          final preferencesStore = _CountingPreferencesStore(delegate);
          SharedPreferencesStorePlatform.instance = preferencesStore;
          SharedPreferences.resetStatic();
          addTearDown(() {
            SharedPreferencesStorePlatform.instance = delegate;
            SharedPreferences.resetStatic();
          });
          final coordinator = StorageOperationCoordinator();
          final registry = PluginStorageOwnershipRegistry(
            namespaceIdentity: (namespace) => namespace.toLowerCase(),
            preferencesKey: preferenceKey,
            serializePublication: coordinator.serializePublication,
          );
          await registry.initialize();
          final section = KvStoreExportSection(
            store: MockKvStore(),
            ownership: registry,
            coordinator: coordinator,
          );

          await runZoned(
            () => section.importJson(
              StringJsonInput(
                '{"namespaces":{},"ownership":[{"pluginId":"second",'
                '"namespace":"second"}]}',
              ),
              ConflictStrategy.overwrite,
            ),
            zoneValues: {kvStoreCurrentAuthorizationZoneKey: () async => true},
          );

          expect(preferencesStore.setCalls, 1);
          expect(registry.ownerForCanonicalNamespace('second'), 'second');
          expect(registry.records, hasLength(1));
          expect(registry.records.single.pluginId, 'second');
          expect(registry.records.single.namespace, 'second');
        },
      );
    });
  });
}

class _CountingPreferencesStore extends SharedPreferencesStorePlatform {
  _CountingPreferencesStore(this.delegate);

  final SharedPreferencesStorePlatform delegate;
  var setCalls = 0;

  @override
  Future<bool> clear() => delegate.clear();

  @override
  Future<Map<String, Object>> getAll() => delegate.getAll();

  @override
  Future<bool> remove(String key) => delegate.remove(key);

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    setCalls++;
    return delegate.setValue(valueType, key, value);
  }
}

class _BlockingKvStore extends MockKvStore {
  final setStarted = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> set({
    String namespace = "default",
    required String key,
    required Object value,
  }) async {
    if (!setStarted.isCompleted) setStarted.complete();
    await release.future;
    await super.set(namespace: namespace, key: key, value: value);
  }
}
