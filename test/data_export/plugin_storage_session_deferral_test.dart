import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/plugins/plugin_grinder.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_result.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../plugins/extension_management_harness.dart';
import '../plugins/plugin_test_helpers.dart';

const _omitSessionDeferral =
    String.fromEnvironment('C7_FAULT_OMIT_SESSION_DEFERRAL') == '1';

class _CountingStore extends FakeKeyValueStoreService {
  int setCalls = 0;
  final firstSet = Completer<void>();

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
    if (!firstSet.isCompleted) firstSet.complete();
    await super.set(namespace: namespace, key: key, value: value);
  }
}

class _WebSocketFixture {
  final HttpServer server;
  final List<WebSocket> sockets = [];
  final List<Object?> frames = [];
  final connected = Completer<void>();
  final closed = Completer<void>();

  _WebSocketFixture._(this.server);

  static Future<_WebSocketFixture> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _WebSocketFixture._(server);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      fixture.sockets.add(socket);
      if (!fixture.connected.isCompleted) fixture.connected.complete();
      socket.listen(
        fixture.frames.add,
        onDone: () {
          if (!fixture.closed.isCompleted) fixture.closed.complete();
        },
      );
    });
    return fixture;
  }

  Future<void> dispose() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }

  String get url => 'ws://127.0.0.1:${server.port}/session';
}

class _ManualPeriodicTimer implements Timer {
  _ManualPeriodicTimer(this._callback);

  final void Function(Timer) _callback;
  bool _active = true;
  int _tick = 0;

  void fire() {
    if (!_active) return;
    _tick++;
    _callback(this);
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;
}

Future<PluginGrinder> _loadGrinder(
  ExtensionManagementHarness harness,
  _WebSocketFixture fixture,
  String pluginId, {
  bool blockDisconnect = false,
}) async {
  final registered = harness.manager.emitStream
      .where((event) => event['event'] == 'registered')
      .first;
  final manifest = testManifest(
    pluginId,
    permissions: const {
      PluginPermissions.emit,
      PluginPermissions.networkWebsocket,
      PluginPermissions.pluginStorage,
    },
    drivers: [
      PluginDriverDeclaration.fromJson({
        'id': 'grinder',
        'type': 'grinder',
        'capabilities': ['startStop'],
      }),
    ],
  );
  final disconnect = blockDisconnect
      ? '''
        return new Promise((resolve) => {
          globalThis.releaseDisconnect = () => resolve();
        });
      '''
      : '''
        if (handle === null) return;
        const closing = handle;
        handle = null;
        return context.transport.close(closing, capability);
      ''';
  await harness.manager.loadPlugin(
    id: pluginId,
    manifest: manifest,
    settings: const {},
    jsCode:
        '''
      function createPlugin(host) {
        let context;
        let handle;
        return {
          id: ${jsonEncode(pluginId)},
          onLoad() {
            return host.devices.register(
              {driverId: "grinder", instanceId: "one", name: "Grinder"},
              {
                async connect(value) {
                  context = value;
                  const opened = await context.transport.open({
                    kind: "websocket",
                    url: "${fixture.url}"
                  });
                  handle = opened.handle;
                  await context.publish({state: "idle"});
                },
                disconnect(_payload, capability) { $disconnect },
                start() { return context.publish({state: "grinding"}); },
                stop() { return context.publish({state: "idle"}); }
              }
            ).then(() => host.emit("registered", "ready"));
          },
          onUnload() { host.emit("unloading", "started"); }
        };
      }
    ''',
  );
  await registered;
  return harness.manager.deviceService.registeredGrinders.last;
}

Future<File> _archive(Directory root, String pluginId) async =>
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

  test('real live restoration session is detected until disconnect', () async {
    final fixture = await _WebSocketFixture.start();
    final harness = await ExtensionManagementHarness.start();
    addTearDown(() async {
      await harness.dispose();
      await fixture.dispose();
    });
    const pluginId = 'session.detected.plugin';
    final grinder = await _loadGrinder(harness, fixture, pluginId);

    expect(harness.manager.hasLiveRestorationSession({pluginId}), isFalse);
    await grinder.onConnect();
    await fixture.connected.future;
    expect(harness.manager.activePendingDeviceInvocationCount, 0);
    expect(harness.manager.deviceConnectAttemptCount, 0);
    expect(harness.manager.hasLiveRestorationSession({pluginId}), isTrue);

    await grinder.disconnect();
    await fixture.closed.future.timeout(const Duration(seconds: 2));
    expect(harness.manager.hasLiveRestorationSession({pluginId}), isFalse);
  });

  test(
    'registration, unrelated sessions, and stale generations do not defer',
    () async {
      final fixture = await _WebSocketFixture.start();
      final harness = await ExtensionManagementHarness.start();
      addTearDown(() async {
        await harness.dispose();
        await fixture.dispose();
      });
      const affectedId = 'session.affected.plugin';
      const unrelatedId = 'session.unrelated.plugin';
      final affected = await _loadGrinder(
        harness,
        fixture,
        affectedId,
        blockDisconnect: true,
      );
      expect(harness.manager.hasLiveRestorationSession({affectedId}), isFalse);

      final unrelated = await _loadGrinder(harness, fixture, unrelatedId);
      await unrelated.onConnect();
      await fixture.connected.future;
      expect(harness.manager.hasLiveRestorationSession({affectedId}), isFalse);
      expect(harness.manager.hasLiveRestorationSession({unrelatedId}), isTrue);

      await affected.onConnect();
      expect(harness.manager.hasLiveRestorationSession({affectedId}), isTrue);
      final reload = harness.manager.loadPlugin(
        id: affectedId,
        manifest: testManifest(
          affectedId,
          permissions: const {
            PluginPermissions.emit,
            PluginPermissions.networkWebsocket,
            PluginPermissions.pluginStorage,
          },
          drivers: [
            PluginDriverDeclaration.fromJson({
              'id': 'grinder',
              'type': 'grinder',
              'capabilities': ['startStop'],
            }),
          ],
        ),
        settings: const {},
        jsCode:
            '''
        function createPlugin(host) {
          return {
            id: "$affectedId",
            onLoad() {},
            onUnload() {}
          };
        }
      ''',
      );
      await Future<void>.value();
      expect(harness.manager.hasLiveRestorationSession({affectedId}), isFalse);
      expect(
        harness.manager.hasLiveRestorationSession({affectedId, unrelatedId}),
        isTrue,
      );
      harness.manager.js.evaluate('globalThis.releaseDisconnect();');
      while (harness.manager.js.executePendingJob() > 0) {}
      await reload;
    },
  );

  test('real session deferral releases once without disconnect or replay', () async {
    final fixture = await _WebSocketFixture.start();
    final harness = await ExtensionManagementHarness.start();
    final root = await Directory.systemTemp.createTemp('session-deferral-');
    addTearDown(() async {
      await harness.dispose();
      await fixture.dispose();
      await root.delete(recursive: true);
    });
    const pluginId = 'session.restore.plugin';
    final grinder = await _loadGrinder(harness, fixture, pluginId);
    await grinder.onConnect();
    await fixture.connected.future;

    final store = _CountingStore();
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: store.namespaceIdentity,
      preferencesKey: 'session.restore.ownership',
    );
    await ownership.initialize();
    await ownership.registerExplicit(pluginId: pluginId, namespace: pluginId);
    final handler = createProductionDataExportHandler(
      admission: harness.manager.admission,
      tempDirParent: root,
      pluginStorageRestoreSafe: () async => true,
      pluginStorageSessionActive: _omitSessionDeferral
          ? (_) => false
          : (ids) => harness.manager.hasLiveRestorationSession(ids),
      sections: [
        KvStoreExportSection(
          store: store,
          pluginStore: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
          admission: harness.manager.admission,
        ),
      ],
    );
    addTearDown(handler.dispose);
    final archive = await _archive(root, pluginId);
    final app = Router().plus;
    handler.addRoutes(app);

    late _ManualPeriodicTimer timer;
    await runZoned(
      () async {
        final outcome = await handler.importFromZipFile(
          archive,
          ConflictStrategy.overwrite,
          extensionsAuthorized: true,
          authorizationRevalidator: () async => true,
        );
        expect(
          outcome.pendingImportId,
          isNotNull,
          reason: 'SESSION_DEFERRAL_OMITTED_IMPORT_EXECUTED',
        );
        expect(outcome.phase.status, DataTransferStatus.pending);
        expect(store.setCalls, 0);
        expect(fixture.closed.isCompleted, isFalse);
        expect(fixture.frames, isEmpty);

        await grinder.disconnect();
        await fixture.closed.future.timeout(const Duration(seconds: 2));
        timer.fire();
        await store.firstSet.future;
        await handler.pendingPumpSettled;
        expect(store.setCalls, 1);
        expect(await store.get(namespace: pluginId, key: 'key'), 'value');
        expect(fixture.frames, isEmpty);

        final status = await app.call(
          Request(
            'GET',
            Uri.parse(
              'http://localhost/api/v1/data/import/${outcome.pendingImportId}',
            ),
            context: {
              extensionManagementRevalidatorContextKey:
                  ExtensionManagementRevalidator(
                    null,
                    harness.tokens,
                    managerToken,
                    null,
                  ),
            },
          ),
        );
        expect(status.statusCode, 200);
        expect(jsonDecode(await status.readAsString())['status'], 'completed');
        timer.fire();
        await handler.pendingPumpSettled;
        expect(store.setCalls, 1);
        expect(fixture.frames, isEmpty);
      },
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, duration, callback) {
          timer = _ManualPeriodicTimer(callback);
          return timer;
        },
      ),
    );
  });

  test('session settling during safety await still defers', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('session-deferral-');
    addTearDown(() => root.delete(recursive: true));
    const pluginId = 'mid-await.plugin';
    final store = _CountingStore();
    final ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: store.namespaceIdentity,
    );
    await ownership.initialize();
    await ownership.registerExplicit(pluginId: pluginId, namespace: pluginId);
    final safetyEntered = Completer<void>();
    final safetyResult = Completer<bool>();
    var sessionActive = false;
    final handler = DataExportHandler(
      sections: [
        KvStoreExportSection(
          store: store,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
      ],
      tempDirParent: root,
      pluginStorageRestoreSafe: () {
        safetyEntered.complete();
        return safetyResult.future;
      },
      pluginStorageSessionActive: (_) => sessionActive,
      admission: DeviceOperationAdmission(),
    );
    addTearDown(handler.dispose);

    final import = handler.importFromZipFile(
      await _archive(root, pluginId),
      ConflictStrategy.overwrite,
      extensionsAuthorized: true,
      authorizationRevalidator: () async => true,
    );
    await safetyEntered.future;
    sessionActive = true;
    safetyResult.complete(true);
    final outcome = await import;

    expect(
      outcome.pendingImportId,
      isNotNull,
      reason: 'MID_AWAIT_SESSION_RACE',
    );
    expect(store.setCalls, 0);
    expect(await store.get(namespace: pluginId, key: 'key'), isNull);
  });

  test(
    'ordinary archive without a live plugin session imports normally',
    () async {
      final root = await Directory.systemTemp.createTemp('session-deferral-');
      addTearDown(() => root.delete(recursive: true));
      final store = _CountingStore();
      final handler = DataExportHandler(
        sections: [
          KvStoreExportSection(
            store: store,
            coordinator: StorageOperationCoordinator(),
          ),
        ],
        tempDirParent: root,
        pluginStorageRestoreSafe: () async => true,
        pluginStorageSessionActive: _omitSessionDeferral ? null : (_) => false,
      );
      addTearDown(handler.dispose);
      final archive = File('${root.path}/ordinary-import.zip')
        ..writeAsBytesSync(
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
                      'ordinary': {'key': 'value'},
                    },
                  }),
                ),
              ),
          ),
        );

      final outcome = await handler.importFromZipFile(
        archive,
        ConflictStrategy.overwrite,
        extensionsAuthorized: true,
      );

      expect(
        outcome.phase.status,
        DataTransferStatus.complete,
        reason: 'ORDINARY_ARCHIVE_CONTROL_FAILED',
      );
      expect(await store.get(namespace: 'ordinary', key: 'key'), 'value');
    },
  );

  test(
    'live affected plugin session defers the whole selected import',
    () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('session-deferral-');
      addTearDown(() => root.delete(recursive: true));
      final store = FakeKeyValueStoreService();
      final ownership = PluginStorageOwnershipRegistry(
        namespaceIdentity: store.namespaceIdentity,
      );
      await ownership.initialize();
      await ownership.registerExplicit(
        pluginId: 'affected.plugin',
        namespace: 'affected.plugin',
      );
      final section = KvStoreExportSection(
        store: store,
        ownership: ownership,
        coordinator: StorageOperationCoordinator(),
      );
      final handler = DataExportHandler(
        sections: [section],
        tempDirParent: root,
        pluginStorageRestoreSafe: () async => true,
        pluginStorageSessionActive: (pluginIds) =>
            pluginIds.contains('affected.plugin'),
      );
      addTearDown(handler.dispose);
      final archive = File('${root.path}/import.zip')
        ..writeAsBytesSync(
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
                      'affected.plugin': {'key': 'value'},
                    },
                    'ownership': [
                      {
                        'pluginId': 'affected.plugin',
                        'namespace': 'affected.plugin',
                      },
                    ],
                  }),
                ),
              ),
          ),
        );

      final outcome = await handler.importFromZipFile(
        archive,
        ConflictStrategy.overwrite,
        extensionsAuthorized: true,
        authorizationRevalidator: () async => true,
      );

      expect(outcome.pendingImportId, isNotNull);
      expect(outcome.phase.status, DataTransferStatus.pending);
      expect(await store.get(namespace: 'affected.plugin', key: 'key'), isNull);
    },
  );
}
