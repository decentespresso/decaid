import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data_export/streaming_test_helpers.dart';

const _pluginId = 'restore-admission.reaplugin';
const _pluginKey = 'perDevice';
const _pluginValue = {
  'one': {'squareButtonShot': false, 'usbPower': true},
  'two': {'squareButtonShot': true, 'usbPower': false},
};

const _fixtureFault = String.fromEnvironment(
  'PLUGIN_RESTORE_FIXTURE_FAULT',
  defaultValue: 'control',
);

bool get _omitOwnership => _fixtureFault == 'omit_ownership';
bool get _omitAdmission => _fixtureFault == 'omit_admission';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cold-start plugin export preserves stored values', () async {
    final directory = await Directory.systemTemp.createTemp(
      'plugin-export-invariant-',
    );
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);

    final restStore = HiveStoreService(defaultNamespace: 'kvStore');
    final pluginStore = HiveStoreService(defaultNamespace: 'plugins');
    await restStore.initialize();
    await pluginStore.initialize();
    await pluginStore.set(
      namespace: 'Skale',
      key: _pluginKey,
      value: _pluginValue,
    );

    SharedPreferences.setMockInitialValues({});
    final ownership = _omitOwnership
        ? null
        : PluginStorageOwnershipRegistry(
            namespaceIdentity: pluginStore.namespaceIdentity,
            preferencesKey: 'fixture.plugin.ownership',
          );
    await ownership?.initialize();
    await ownership?.registerExplicit(pluginId: 'Skale', namespace: 'Skale');

    final sink = CapturingJsonSink();
    await KvStoreExportSection(
      store: restStore,
      pluginStore: pluginStore,
      ownership: ownership,
      coordinator: StorageOperationCoordinator(),
    ).exportJson(sink);
    final namespaces = (jsonDecode(sink.json) as Map)['namespaces'] as Map;

    if (!namespaces.containsKey('skale') ||
        jsonEncode((namespaces['skale'] as Map)[_pluginKey]) !=
            jsonEncode(_pluginValue)) {
      fail(
        'PLUGIN_BACKUP_COLD_START_LOSS: cold-start export omitted the '
        'owned plugin value; fault=$_fixtureFault payload=${sink.json}',
      );
    }
  });

  test(
    'restoration admission refuses a plugin load before QuickJS backend',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'plugin-admission-invariant-',
      );
      addTearDown(() async {
        await Hive.close();
        await root.delete(recursive: true);
      });
      Hive.init(root.path);
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger
        ..setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        )
        ..setMockMessageHandler('flutter/assets', (_) async => null);
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          )
          ..setMockMessageHandler('flutter/assets', null);
      });

      final store = HiveStoreService(defaultNamespace: 'plugins');
      await store.initialize();
      final sharedAdmission = DeviceOperationAdmission();
      final service = PluginLoaderService(
        kvStore: store,
        admission: _omitAdmission ? null : sharedAdmission,
      );
      addTearDown(service.dispose);
      await service.initialize();

      final source = Directory('${root.path}/source')..createSync();
      File('${source.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': _pluginId,
          'author': 'Test',
          'name': 'Admission fixture',
          'description': 'Admission fixture',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': ['emit', 'pluginStorage'],
          'settings': <String, dynamic>{},
          'api': <Object>[],
        }),
      );
      File('${source.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return {
    id: "$_pluginId",
    onLoad() { host.emit("backend-reached", {value: true}); },
    onUnload() {},
    onEvent() {}
  };
}
''');
      await service.addPlugin(source.path);

      final restoration = sharedAdmission.tryAcquireRestoration();
      expect(restoration.isAdmitted, isTrue);
      final lease = restoration.value!;
      addTearDown(() => sharedAdmission.release(lease));

      Object? loadError;
      try {
        await service.loadPlugin(_pluginId);
      } catch (error) {
        loadError = error;
      }

      if (loadError == null || service.isPluginLoaded(_pluginId)) {
        fail(
          'PLUGIN_RESTORE_ADMISSION_BYPASS: plugin load reached the backend '
          'while restoration was admitted; loadError=$loadError',
        );
      }
      expect(loadError, isA<StorageOperationException>());
    },
  );

  test(
    'loader maintenance restores a running plugin under the restricted flag',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'plugin-loader-restore-invariant-',
      );
      addTearDown(() async {
        await Hive.close();
        await root.delete(recursive: true);
      });
      Hive.init(root.path);
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger
        ..setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        )
        ..setMockMessageHandler('flutter/assets', (_) async => null);
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          )
          ..setMockMessageHandler('flutter/assets', null);
      });

      final store = HiveStoreService(defaultNamespace: 'plugins');
      await store.initialize();
      final service = PluginLoaderService(kvStore: store);
      addTearDown(service.dispose);
      await service.initialize();
      const id = 'loader-restricted-restore.reaplugin';
      final source = Directory('${root.path}/source')..createSync();
      File('${source.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': id,
          'author': 'Test',
          'name': 'Loader restricted restore',
          'description': 'Loader restricted restore',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': ['api', 'emit', 'pluginStorage'],
          'settings': <String, dynamic>{},
          'api': <Object>[],
        }),
      );
      File('${source.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return {
    id: "$id",
    onLoad() {
      globalThis.loaderRestoreCount = (globalThis.loaderRestoreCount || 0) + 1;
      host.emit("loaded", String(globalThis.loaderRestoreCount));
      if (globalThis.loaderRestoreCount > 1) {
        new Promise((resolve) => { globalThis.releaseDelayed = resolve; }).then(() => {
          fetch("http://127.0.0.1:1/loader-delayed").then(
            () => host.emit("action", "RESTORE_ASYNC_AUTHORITY_LEAK"),
            error => host.emit("action", String(error))
          );
        });
      }
    }
  };
}
''');
      await service.addPlugin(source.path);
      final loaded = service.pluginManager.emitStream
          .where((event) => event['event'] == 'loaded')
          .map((event) => event['payload'] as String);
      await service.loadPlugin(id);
      expect(await loaded.first.timeout(const Duration(seconds: 2)), '1');

      await service.runStorageMaintenance({id}, () async {});
      expect(service.isPluginLoaded(id), isTrue);
      expect(await loaded.first.timeout(const Duration(seconds: 2)), '2');

      var actionCalled = false;
      Object? refusal;
      try {
        await service.runStorageMaintenance({id}, () async {
          actionCalled = true;
          await store.set(
            namespace: id,
            key: 'RETIREMENT_BEFORE_LIVE_AUTH',
            value: true,
          );
        }, preRetirementRevalidation: () async => false);
      } catch (error) {
        refusal = error;
      }
      if (actionCalled ||
          !service.isPluginLoaded(id) ||
          await store.get(namespace: id, key: 'RETIREMENT_BEFORE_LIVE_AUTH') !=
              null) {
        fail(
          'RETIREMENT_BEFORE_LIVE_AUTH: revoked maintenance retired or wrote '
          'before the final live authorization check',
        );
      }
      expect(refusal, isA<StorageOperationException>());

      final action = service.pluginManager.emitStream
          .where((event) => event['event'] == 'action')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      service.pluginManager.js.evaluate('globalThis.releaseDelayed();');
      while (service.pluginManager.js.executePendingJob() > 0) {}
      expect(await action, contains('restore-triggered'));
    },
  );

  test('ordinary storage controls survive fixture faults', () async {
    final directory = await Directory.systemTemp.createTemp(
      'plugin-control-invariant-',
    );
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    final store = HiveStoreService(defaultNamespace: 'kvStore');
    await store.initialize();
    await store.set(namespace: 'ordinary', key: 'value', value: 'preserved');

    final sink = CapturingJsonSink();
    await KvStoreExportSection(
      store: store,
      coordinator: StorageOperationCoordinator(),
    ).exportJson(sink);
    final namespaces = (jsonDecode(sink.json) as Map)['namespaces'] as Map;
    expect((namespaces['ordinary'] as Map)['value'], 'preserved');

    expect(await store.get(namespace: 'ordinary', key: 'value'), 'preserved');
  });
}
