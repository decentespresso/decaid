import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PluginLoaderService service;
  late FakeKeyValueStoreService store;
  late StreamSubscription<Map<String, dynamic>> eventsSubscription;
  final events = <Map<String, dynamic>>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugin_loader_lifecycle');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => tempDir.path,
      )
      ..setMockMessageHandler('flutter/assets', (_) async => null);
    store = FakeKeyValueStoreService();
    service = PluginLoaderService(kvStore: store);
    eventsSubscription = service.pluginManager.emitStream.listen(events.add);
    await service.initialize();
  });

  tearDown(() async {
    await eventsSubscription.cancel();
    await service.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      )
      ..setMockMessageHandler('flutter/assets', null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> install(String id, {String onUnload = ''}) async {
    final source = Directory('${tempDir.path}/source-$id')
      ..createSync(recursive: true);
    File('${source.path}/manifest.json').writeAsStringSync(
      jsonEncode({
        'id': id,
        'author': 'Test',
        'name': id,
        'description': 'Lifecycle fixture',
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
    id: "$id",
    onLoad() {
      host.storage({type: "read", key: "unload", version: 2, requestId: 1});
    },
    onUnload() { $onUnload },
    onEvent(event) {
      if (event.name === "storageResult") host.emit("observed", event.payload);
    }
  };
}
''');
    await service.addPlugin(source.path);
  }

  Future<void> waitForObserved(int count) async {
    if (events.where((event) => event['event'] == 'observed').length >= count) {
      return;
    }
    final completer = Completer<void>();
    late StreamSubscription<Map<String, dynamic>> subscription;
    subscription = service.pluginManager.emitStream.listen((event) {
      if (events.where((event) => event['event'] == 'observed').length >=
              count &&
          !completer.isCompleted) {
        completer.complete();
        unawaited(subscription.cancel());
      }
    });
    await completer.future;
  }

  test('dispose bounds unresolved admission and preserves its count', () {
    fakeAsync((async) {
      final admission = DeviceOperationAdmission(
        closeTimeout: const Duration(seconds: 10),
      );
      final localService = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        admission: admission,
      );
      final lease = admission
          .tryAcquireHostOperation(HostOperationKind.connection)
          .value!;
      final backend = Completer<void>();
      final tracked = admission.trackBackend(lease, backend.future);
      Object? failure;
      var done = false;
      localService.dispose().then<void>(
        (_) => done = true,
        onError: (Object error, StackTrace _) {
          failure = error;
          done = true;
        },
      );

      async.elapse(const Duration(seconds: 10));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(failure, isA<DeviceOperationAdmissionException>());
      expect(localService.lifecycle, PluginLoaderLifecycle.disposed);
      expect(admission.isClosing, isTrue);
      expect(admission.isClosed, isFalse);
      expect(admission.activeOperationCount, 1);
      expect(admission.unresolvedBackendCount, 1);

      backend.complete();
      async.flushMicrotasks();
      expect(admission.activeOperationCount, 0);
      expect(admission.unresolvedBackendCount, 0);
      expect(admission.isClosed, isTrue);
      tracked.ignore();
    });
  });

  test('lifecycle mutation reserves host admission before lock work', () async {
    const id = 'admission-race.storage.reaplugin';
    await install(id);

    final loading = service.loadPlugin(id);
    final restoration = service.pluginManager.admission.tryAcquireRestoration();

    expect(restoration.isRefused, isTrue);
    expect(restoration.code, AdmissionRefusalCode.activeOperation);
    if (restoration.value != null) {
      service.pluginManager.admission.release(restoration.value!);
    }
    await loading;
  });

  test(
    'retires before restore, drains unload write, and reloads after guard',
    () async {
      const id = 'lifecycle.storage.reaplugin';
      await install(
        id,
        onUnload:
            'host.storage({type: "write", key: "unload", data: "done", '
            'version: 2, requestId: 2});',
      );
      await service.loadPlugin(id);
      await waitForObserved(1);

      final actionEntered = Completer<void>();
      final releaseGuard = Completer<void>();
      final maintenance = service.runStorageMaintenance({id}, () async {
        expect(service.isPluginLoaded(id), isFalse);
        actionEntered.complete();
        await service.pluginManager.storageCoordinator.runMaintenance(
          {id},
          () async {
            expect(
              await store.get(namespace: id, key: 'unload'),
              'done',
              reason: '$events',
            );
            await releaseGuard.future;
          },
        );
      });

      await actionEntered.future;
      expect(service.isPluginLoaded(id), isFalse);
      releaseGuard.complete();
      await maintenance;
      await waitForObserved(2);

      final observed = events
          .where((event) => event['event'] == 'observed')
          .map((event) => event['payload'])
          .toList();
      expect(observed.last['ok'], isTrue);
      expect(observed.last['value'], 'done');
      expect(service.isPluginLoaded(id), isTrue);
    },
  );

  test('revalidates authority before every plugin retirement', () async {
    const first = 'revalidation-first.storage.reaplugin';
    const second = 'revalidation-second.storage.reaplugin';
    await install(
      first,
      onUnload:
          'host.storage({type: "write", key: "retired", data: "first", '
          'version: 2, requestId: 2});',
    );
    await install(
      second,
      onUnload:
          'host.storage({type: "write", key: "retired", data: "second", '
          'version: 2, requestId: 2});',
    );
    await service.loadPlugin(first);
    await service.loadPlugin(second);

    var checks = 0;
    await expectLater(
      service.runStorageMaintenance(
        {first, second},
        () async => fail('RETIRED_AFTER_AUTHORITY_REVOKED'),
        preRetirementRevalidation: () async {
          checks++;
          return checks < 2;
        },
      ),
      throwsA(anything),
    );

    expect(checks, 2, reason: 'RETIRED_AFTER_AUTHORITY_REVOKED');
    final retiredValues = [
      await store.get(namespace: first, key: 'retired'),
      await store.get(namespace: second, key: 'retired'),
    ];
    expect(
      retiredValues.whereType<String>(),
      hasLength(1),
      reason: 'RETIRED_AFTER_AUTHORITY_REVOKED',
    );
    expect(
      retiredValues.where((value) => value == null),
      hasLength(1),
      reason: 'RETIRED_AFTER_AUTHORITY_REVOKED',
    );
  });

  test('concurrent disable is refused during maintenance', () async {
    const id = 'lock.storage.reaplugin';
    await install(id);
    await service.loadPlugin(id);

    final actionEntered = Completer<void>();
    final release = Completer<void>();
    final maintenance = service.runStorageMaintenance({id}, () async {
      actionEntered.complete();
      await release.future;
    });
    await actionEntered.future;

    await expectLater(
      Future<void>.sync(() => service.disablePlugin(id)),
      throwsA(isA<StorageOperationException>()),
    );
    expect(service.isPluginLoaded(id), isFalse);

    release.complete();
    await maintenance;
    expect(await service.shouldAutoLoad(id), isFalse);
  });

  test('unresolved quarantined writes refuse maintenance', () async {
    const id = 'quarantine.storage.reaplugin';
    final coordinator = StorageOperationCoordinator(
      limits: const StorageOperationLimits(
        operationTimeout: Duration(milliseconds: 1),
      ),
    );
    final write = coordinator.write(
      id,
      'stuck',
      () => Completer<void>().future,
    );
    await expectLater(
      write,
      throwsA(
        isA<StorageOperationException>().having(
          (error) => error.code,
          'code',
          StorageErrorCode.writeIndeterminate,
        ),
      ),
    );
    expect(coordinator.isQuarantined(id, 'stuck'), isTrue);
    await expectLater(
      coordinator.runMaintenance({id}, () async {}),
      throwsA(
        isA<StorageOperationException>().having(
          (error) => error.code,
          'code',
          StorageErrorCode.unresolvedWrites,
        ),
      ),
    );
  });

  test(
    'ineligible previously running plugin is not reported as restored',
    () async {
      const id = 'ineligible.storage.reaplugin';
      await install(id);
      await service.loadPlugin(id);
      service.suppressLoad(id);

      await expectLater(
        service.runStorageMaintenance({id}, () async {}),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('no longer eligible'),
          ),
        ),
      );
      expect(service.isPluginLoaded(id), isFalse);
    },
  );

  test(
    'removed plugin and reload failure are reported without false success',
    () async {
      const id = 'removed.storage.reaplugin';
      await install(id);
      await service.loadPlugin(id);
      Directory('${tempDir.path}/plugins/$id').deleteSync(recursive: true);

      await expectLater(
        service.runStorageMaintenance({id}, () async {}),
        throwsA(anything),
      );
      expect(service.isPluginLoaded(id), isFalse);
    },
  );
}
