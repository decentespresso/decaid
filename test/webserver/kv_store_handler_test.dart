import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../helpers/fake_time.dart';
import '../plugins/plugin_test_helpers.dart';

class _GatedStore extends FakeKeyValueStoreService {
  final log = <String>[];
  Completer<void>? gate;

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    final pending = gate;
    gate = null;
    if (pending != null) await pending.future;
    log.add('set $value');
    await super.set(namespace: namespace, key: key, value: value);
  }

  @override
  Future<bool> delete({
    String namespace = 'default',
    required String key,
  }) async {
    log.add('delete');
    return super.delete(namespace: namespace, key: key);
  }
}

void main() {
  late _GatedStore store;
  late StorageOperationCoordinator coordinator;
  late RouterPlus app;

  setUp(() {
    store = _GatedStore();
    coordinator = StorageOperationCoordinator(
      limits: const StorageOperationLimits(
        operationTimeout: Duration(seconds: 2),
      ),
    );
    app = Router().plus;
    KvStoreHandler(coordinator: coordinator, store: store).addRoutes(app);
  });

  Future<Response> send(String method, String path, [String? body]) async =>
      await app.call(
        Request(method, Uri.parse('http://localhost$path'), body: body),
      );

  Future<List<Object?>> sendJson(
    String method,
    String path, [
    String? body,
  ]) async {
    final response = await send(method, path, body);
    return [response.statusCode, jsonDecode(await response.readAsString())];
  }

  Map<String, String> error(StorageErrorCode code) => {
    'error': code.wireName,
    'message': code.message,
  };

  test('protected plugin namespaces require extensions:manage for every REST operation', () async {
    SharedPreferences.setMockInitialValues({});
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: (namespace) => namespace.toLowerCase(),
      preferencesKey: 'kv.auth.ownership',
    );
    await ownership.initialize();
    await ownership.registerExplicit(pluginId: 'skale', namespace: 'skale');
    final tokens = ProxyTokenService()
      ..registerToken(
        'manager',
        const ProxyCaller(
          id: 'manager',
          scopes: {ProxyTokenService.scopeExtensionsManage},
        ),
      );
    final guardedApp = Router().plus;
    KvStoreHandler(
      coordinator: coordinator,
      store: store,
      ownership: ownership,
    ).addRoutes(guardedApp);
    final origins = ExtensionManagementBrowserOrigins(
      apiListenerPort: () => 8080,
      pagePorts: () => const {25707},
      deviceAddresses: () async => const {'192.168.12.64'},
    );
    final guarded = const Pipeline()
        .addMiddleware(browserAdmissionMiddleware(origins))
        .addMiddleware(
          extensionManagementAuthMiddleware(
            tokens,
            requireExtensionManagementAuthorization: () async => true,
          ),
        )
        .addHandler(guardedApp.call);

    Future<Response> sendGuarded(
      String method,
      String path, [
      String? body,
      String? token,
      String? origin,
    ]) async => await guarded(
      Request(
        method,
        Uri.parse('http://localhost$path'),
        body: body,
        headers: {
          if (token != null) 'authorization': 'Bearer $token',
          'origin': ?origin,
        },
      ),
    );

    for (final (method, path, body) in [
      ('GET', '/api/v1/store/skale', null),
      ('GET', '/api/v1/store/skale/key', null),
      ('GET', '/api/v1/store/skale?full=1', null),
      ('POST', '/api/v1/store/skale/key', 'true'),
      ('DELETE', '/api/v1/store/skale/key', null),
    ]) {
      final response = await sendGuarded(method, path, body);
      expect(response.statusCode, 401, reason: '$method $path');
      expect(store.log, isEmpty);
    }

    final authorized = await sendGuarded(
      'POST',
      '/api/v1/store/skale/key',
      'true',
      'manager',
    );
    expect(authorized.statusCode, 200);
  });

  test(
    'queued REST write crossing ownership publication is refused at dispatch',
    () async {
      SharedPreferences.setMockInitialValues({});
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: (namespace) => namespace.toLowerCase(),
        preferencesKey: 'kv.crossing.ownership',
        serializePublication: coordinator.serializePublication,
      );
      await ownership.initialize();
      final tokens = ProxyTokenService()
        ..registerToken(
          'manager',
          const ProxyCaller(
            id: 'manager',
            scopes: {ProxyTokenService.scopeExtensionsManage},
          ),
        );
      final guardedApp = Router().plus;
      KvStoreHandler(
        coordinator: coordinator,
        store: store,
        ownership: ownership,
      ).addRoutes(guardedApp);
      final guarded = const Pipeline()
          .addMiddleware(
            browserAdmissionMiddleware(
              ExtensionManagementBrowserOrigins(
                apiListenerPort: () => 8080,
                pagePorts: () => const {25707},
                deviceAddresses: () async => const {'192.168.12.64'},
              ),
            ),
          )
          .addMiddleware(
            extensionManagementAuthMiddleware(
              tokens,
              requireExtensionManagementAuthorization: () async => true,
            ),
          )
          .addHandler(guardedApp.call);

      final gate = Completer<void>();
      store.gate = gate;
      final earlier = coordinator.write(
        'crossing',
        'key',
        () => store.set(namespace: 'crossing', key: 'key', value: 'earlier'),
      );
      final queued = guarded(
        Request(
          'POST',
          Uri.parse('http://localhost/api/v1/store/crossing/key'),
          body: '"unauthorized"',
        ),
      );
      await pumpEventQueue();

      final publication = ownership.registerExplicit(
        pluginId: 'crossing',
        namespace: 'crossing',
      );
      gate.complete();
      await earlier;
      await publication;
      expect(ownership.ownerForNamespace('crossing'), 'crossing');

      final response = await queued;
      expect(response.statusCode, 401);
      expect(store.log, ['set earlier']);
      expect(coordinator.isQuarantined('crossing', 'key'), isFalse);
      expect(await store.get(namespace: 'crossing', key: 'key'), 'earlier');
    },
  );

  test(
    'queued REST delete crossing ownership publication is refused at dispatch',
    () async {
      SharedPreferences.setMockInitialValues({});
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: (namespace) => namespace.toLowerCase(),
        preferencesKey: 'kv.crossing.ownership',
        serializePublication: coordinator.serializePublication,
      );
      await ownership.initialize();
      final tokens = ProxyTokenService()
        ..registerToken(
          'manager',
          const ProxyCaller(
            id: 'manager',
            scopes: {ProxyTokenService.scopeExtensionsManage},
          ),
        );
      final guardedApp = Router().plus;
      KvStoreHandler(
        coordinator: coordinator,
        store: store,
        ownership: ownership,
      ).addRoutes(guardedApp);
      final guarded = const Pipeline()
          .addMiddleware(
            browserAdmissionMiddleware(
              ExtensionManagementBrowserOrigins(
                apiListenerPort: () => 8080,
                pagePorts: () => const {25707},
                deviceAddresses: () async => const {'192.168.12.64'},
              ),
            ),
          )
          .addMiddleware(
            extensionManagementAuthMiddleware(
              tokens,
              requireExtensionManagementAuthorization: () async => true,
            ),
          )
          .addHandler(guardedApp.call);

      final gate = Completer<void>();
      store.gate = gate;
      final earlier = coordinator.write(
        'crossing',
        'key',
        () => store.set(namespace: 'crossing', key: 'key', value: 'earlier'),
      );
      final queued = guarded(
        Request(
          'DELETE',
          Uri.parse('http://localhost/api/v1/store/crossing/key'),
        ),
      );
      await pumpEventQueue();

      final publication = ownership.registerExplicit(
        pluginId: 'crossing',
        namespace: 'crossing',
      );
      gate.complete();
      await earlier;
      await publication;
      expect(ownership.ownerForNamespace('crossing'), 'crossing');

      final response = await queued;
      expect(
        response.statusCode,
        401,
        reason: 'DELETE_CROSSED_OWNERSHIP_TRANSITION',
      );
      expect(store.log, ['set earlier']);
      expect(coordinator.isQuarantined('crossing', 'key'), isFalse);
      expect(await store.get(namespace: 'crossing', key: 'key'), 'earlier');
    },
  );

  test(
    'a foreign browser origin cannot use storage in compatibility mode',
    () async {
      SharedPreferences.setMockInitialValues({});
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: (namespace) => namespace.toLowerCase(),
        preferencesKey: 'kv.auth.origin.ownership',
      );
      await ownership.initialize();
      await ownership.registerExplicit(pluginId: 'skale', namespace: 'skale');
      final tokens = ProxyTokenService()
        ..registerToken(
          'manager-origin',
          const ProxyCaller(
            id: 'manager-origin',
            scopes: {ProxyTokenService.scopeExtensionsManage},
          ),
        );
      final guardedApp = Router().plus;
      KvStoreHandler(
        coordinator: coordinator,
        store: store,
        ownership: ownership,
      ).addRoutes(guardedApp);
      final guarded = const Pipeline()
          .addMiddleware(
            browserAdmissionMiddleware(
              ExtensionManagementBrowserOrigins(
                apiListenerPort: () => 8080,
                pagePorts: () => const {25707},
                deviceAddresses: () async => const {'192.168.12.64'},
              ),
            ),
          )
          .addMiddleware(
            extensionManagementAuthMiddleware(
              tokens,
              requireExtensionManagementAuthorization: () async => false,
            ),
          )
          .addHandler(guardedApp.call);

      final foreign = await guarded(
        Request(
          'POST',
          Uri.parse('http://localhost/api/v1/store/skale/key'),
          body: 'true',
          headers: const {
            'origin': 'https://evil.example',
            'authorization': 'Bearer manager-origin',
          },
        ),
      );
      expect(foreign.statusCode, 403);
      expect(await store.get(namespace: 'skale', key: 'key'), isNull);

      final ordinary = await guarded(
        Request(
          'POST',
          Uri.parse('http://localhost/api/v1/store/ordinary/key'),
          body: 'true',
          headers: const {'origin': 'https://evil.example'},
        ),
      );
      expect(ordinary.statusCode, 403);
      expect(ordinary.headers['access-control-allow-origin'], isNull);
      expect(await store.get(namespace: 'ordinary', key: 'key'), isNull);
    },
  );

  test('writes and deletes succeed outside maintenance', () async {
    expect((await send('POST', '/api/v1/store/ns/k', '"v"')).statusCode, 200);
    expect(await store.get(namespace: 'ns', key: 'k'), 'v');
    expect((await send('DELETE', '/api/v1/store/ns/k')).statusCode, 200);
    expect(await store.get(namespace: 'ns', key: 'k'), isNull);

    final missing = await send('DELETE', '/api/v1/store/ns/missing');
    expect(missing.statusCode, 200);
    expect(jsonDecode(await missing.readAsString()), <String, dynamic>{});
  });

  test('reads, writes and deletes are refused while restore holds the '
      'namespace and served again afterwards', () async {
    await store.set(namespace: 'plugin.a', key: 'k', value: 'before');
    store.log.clear();
    final hold = Completer<void>();
    final maintenance = coordinator.runMaintenance({
      'plugin.a',
    }, () => hold.future);
    await Future<void>.delayed(Duration.zero);

    for (final (method, path) in [
      ('GET', '/api/v1/store/plugin.a/k'),
      ('GET', '/api/v1/store/plugin.a'),
      ('GET', '/api/v1/store/plugin.a?full=1'),
      ('POST', '/api/v1/store/plugin.a/k'),
      ('DELETE', '/api/v1/store/plugin.a/k'),
    ]) {
      final response = await send(
        method,
        path,
        method == 'POST' ? '"v"' : null,
      );
      expect(response.statusCode, 503, reason: '$method $path');
      expect(jsonDecode(await response.readAsString()), {
        'error': 'maintenance',
        'message': StorageErrorCode.maintenance.message,
      });
    }
    expect(store.log, isEmpty);
    expect(
      (await send('POST', '/api/v1/store/other/k', '"v"')).statusCode,
      200,
    );

    hold.complete();
    await maintenance;
    expect(await sendJson('GET', '/api/v1/store/plugin.a/k'), [200, 'before']);
    expect(await sendJson('GET', '/api/v1/store/plugin.a'), [
      200,
      ['k'],
    ]);
    expect(await sendJson('GET', '/api/v1/store/plugin.a?full=1'), [
      200,
      {'k': 'before'},
    ]);
    expect(
      (await send('POST', '/api/v1/store/plugin.a/k', '"v"')).statusCode,
      200,
    );
  });

  test('a REST write is ordered after a queued plugin write', () async {
    final gate = Completer<void>();
    store.gate = gate;
    final pluginWrite = coordinator.write(
      'plugin.a',
      'k',
      () => store.set(namespace: 'plugin.a', key: 'k', value: 'plugin'),
    );
    final rest = send('POST', '/api/v1/store/plugin.a/k', '"rest"');
    await pumpEventQueue();
    expect(store.log, isEmpty);

    gate.complete();
    await pluginWrite;
    expect((await rest).statusCode, 200);
    expect(store.log, ['set plugin', 'set rest']);
    expect(await store.get(namespace: 'plugin.a', key: 'k'), 'rest');
  });

  test('timed-out writes return 504 and a quarantined key 503', () async {
    coordinator = StorageOperationCoordinator(
      limits: const StorageOperationLimits(
        operationTimeout: Duration(milliseconds: 100),
      ),
    );
    app = Router().plus;
    KvStoreHandler(coordinator: coordinator, store: store).addRoutes(app);
    store.gate = Completer<void>();

    final stuck = sendJson('POST', '/api/v1/store/ns/k', '"stuck"');
    final queued = sendJson('POST', '/api/v1/store/ns/k', '"queued"');
    expect(await stuck, [504, error(StorageErrorCode.writeIndeterminate)]);
    expect(await queued, [504, error(StorageErrorCode.timeout)]);
    expect(await sendJson('DELETE', '/api/v1/store/ns/k'), [
      503,
      error(StorageErrorCode.quarantined),
    ]);
    expect(store.log, isEmpty);
  });

  test('a full namespace budget returns 503 capacity', () async {
    for (var i = 0; i < 32; i++) {
      coordinator.read('ns', 'r$i', () => Completer<Object?>().future).ignore();
    }
    expect(await sendJson('POST', '/api/v1/store/ns/k', '"v"'), [
      503,
      error(StorageErrorCode.capacity),
    ]);
    expect(store.log, isEmpty);
  });

  test('keys Hive cannot store return 400 invalid_key', () async {
    final key = Uri.encodeComponent('é' * 128);
    expect(await sendJson('POST', '/api/v1/store/ns/$key', '"v"'), [
      400,
      error(StorageErrorCode.invalidKey),
    ]);
    expect(await sendJson('DELETE', '/api/v1/store/ns/${'k' * 256}'), [
      400,
      error(StorageErrorCode.invalidKey),
    ]);
    expect(store.log, isEmpty);
  });

  test('a backend failure returns a bounded 500', () async {
    final failing = _FailingStore();
    app = Router().plus;
    KvStoreHandler(coordinator: coordinator, store: failing).addRoutes(app);

    final response = await send('POST', '/api/v1/store/ns/k', '"v"');
    expect(response.statusCode, 500);
    final body = await response.readAsString();
    expect(jsonDecode(body)['error'], 'storage_error');
    expect(body, isNot(contains('secret')));
  });

  test('a stored value JSON cannot encode returns a bounded 500', () async {
    await store.set(namespace: 'ns', key: 'k', value: double.infinity);

    for (final path in ['/api/v1/store/ns/k', '/api/v1/store/ns?full=1']) {
      final response = await send('GET', path);
      expect(response.statusCode, 500, reason: path);
      final body = await response.readAsString();
      expect(jsonDecode(body), error(StorageErrorCode.storageError));
      expect(body, isNot(contains('Infinity')));
    }
    expect(await sendJson('GET', '/api/v1/store/ns'), [
      200,
      ['k'],
    ]);
  });

  group('against Hive boxes', () {
    late Directory dir;
    late HiveStoreService restStore;
    late HiveStoreService pluginStore;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('kv_store_identity');
      Hive.init(dir.path);
      restStore = HiveStoreService(defaultNamespace: 'kvStore');
      pluginStore = HiveStoreService(defaultNamespace: 'plugins');
      await restStore.initialize();
      await pluginStore.initialize();
      coordinator = StorageOperationCoordinator(
        limits: const StorageOperationLimits(
          operationTimeout: Duration(milliseconds: 200),
        ),
      );
      app = Router().plus;
      KvStoreHandler(coordinator: coordinator, store: restStore).addRoutes(app);
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test(
      'names share an identity exactly when they open the same box',
      () async {
        final names = [
          (restStore, 'default'),
          (restStore, 'kvStore'),
          (restStore, 'KVSTORE'),
          (pluginStore, 'kvStore'),
          (restStore, 'Default'),
          (pluginStore, 'DEFAULT'),
          (pluginStore, 'default'),
          (pluginStore, 'Plugins'),
          (restStore, 'plugins'),
        ];
        for (final (i, (store, namespace)) in names.indexed) {
          await store.set(namespace: namespace, key: 'k$i', value: i);
        }
        for (final (a, nameA) in names) {
          for (final (b, nameB) in names) {
            final sameIdentity =
                a.namespaceIdentity(nameA) == b.namespaceIdentity(nameB);
            final sameBox = (await a.keys(namespace: nameA))
                .toSet()
                .containsAll(await b.keys(namespace: nameB));
            expect(sameBox, sameIdentity, reason: '$nameA vs $nameB');
          }
        }
        expect(
          {for (final (store, name) in names) store.namespaceIdentity(name)},
          {'kvstore', 'default', 'plugins'},
        );
      },
    );

    test(
      'maintenance cannot be bypassed through another name for the box',
      () async {
        await restStore.set(namespace: 'default', key: 'k', value: 'v');
        final hold = Completer<void>();
        final maintenance = coordinator.runMaintenance({
          restStore.namespaceIdentity('kvStore'),
        }, () => hold.future);
        await Future<void>.delayed(Duration.zero);

        for (final (method, path) in [
          ('GET', '/api/v1/store/default/k'),
          ('GET', '/api/v1/store/KVSTORE'),
          ('GET', '/api/v1/store/kvstore?full=1'),
          ('POST', '/api/v1/store/KvStore/k'),
          ('DELETE', '/api/v1/store/default/k'),
        ]) {
          expect(
            await sendJson(method, path, method == 'POST' ? '"x"' : null),
            [503, error(StorageErrorCode.maintenance)],
            reason: '$method $path',
          );
        }
        await expectLater(
          coordinator.write(
            pluginStore.namespaceIdentity('kvStore'),
            'k',
            () => pluginStore.set(namespace: 'kvStore', key: 'k', value: 'x'),
          ),
          throwsA(
            isA<StorageOperationException>().having(
              (e) => e.code,
              'code',
              StorageErrorCode.maintenance,
            ),
          ),
        );
        expect(await sendJson('GET', '/api/v1/store/Default/k'), [200, null]);

        hold.complete();
        await maintenance;
        expect(await sendJson('GET', '/api/v1/store/KVSTORE/k'), [200, 'v']);
      },
    );

    test('quarantine from the plugin store default box holds REST writes to '
        'that box', () async {
      final time = FakeTime();
      await time.run(() async {
        final gate = Completer<void>();
        final settled = Completer<void>();
        final timedOutWrite = expectLater(
          coordinator.write(
            pluginStore.namespaceIdentity('default'),
            'k',
            () async {
              await gate.future;
              await pluginStore.set(
                namespace: 'default',
                key: 'k',
                value: 'old',
              );
              settled.complete();
            },
          ),
          throwsA(isA<StorageOperationException>()),
        );
        await time.elapse(coordinator.limits.operationTimeout);
        await timedOutWrite;

        for (final namespace in ['plugins', 'PLUGINS']) {
          expect(
            await sendJson('POST', '/api/v1/store/$namespace/k', '"new"'),
            [503, error(StorageErrorCode.quarantined)],
          );
        }
        expect(
          (await send('POST', '/api/v1/store/default/k', '"other"')).statusCode,
          200,
        );

        gate.complete();
        await settled.future;
        await time.elapse(Duration.zero);
        expect(coordinator.isQuarantined('plugins', 'k'), isFalse);
        expect(
          (await send('POST', '/api/v1/store/Plugins/k', '"new"')).statusCode,
          200,
        );
        expect(await pluginStore.get(namespace: 'default', key: 'k'), 'new');
        expect(await restStore.get(namespace: 'default', key: 'k'), 'other');
      });
    });
  });
}

class _FailingStore extends FakeKeyValueStoreService {
  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async => throw StateError('secret');
}
