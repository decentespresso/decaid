import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';
import 'package:reaprime/src/services/webserver/data_sync_handler.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';

const _validToken = 'c12-valid-extension-management-token';
const _wrongScopeToken = 'c12-wrong-scope-token';

class _OrdinarySection implements DataExportSection {
  _OrdinarySection(this.value);

  final String value;

  @override
  String get filename => 'ordinary.json';

  @override
  Future<void> exportJson(JsonSink output) async {
    output.writeRaw(
      jsonEncode([
        {'value': value},
      ]),
    );
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async {
    var imported = 0;
    await for (final _ in input.valuesAtDepth(1)) {
      imported++;
    }
    return SectionImportResult(imported: imported);
  }
}

class _FixtureStoreSection implements DataExportSection {
  _FixtureStoreSection(this.payload);

  final Map<String, dynamic> payload;

  @override
  String get filename => 'store.json';

  @override
  Future<void> exportJson(JsonSink output) async {
    output.writeRaw(jsonEncode(payload));
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async {
    await for (final _ in input.valuesAtDepth(3)) {}
    return const SectionImportResult(imported: 1);
  }
}

class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionTimeout = const Duration(seconds: 5);
    return client;
  }
}

class _MappedHiveStore implements KeyValueStoreService {
  _MappedHiveStore(this._delegate);

  final HiveStoreService _delegate;

  String _mapped(String namespace) =>
      namespace.toLowerCase() == 'default' ? 'PeerDefault' : namespace;

  @override
  Future<void> initialize() => _delegate.initialize();

  @override
  List<String> get namespaces => _delegate.namespaces;

  @override
  String namespaceIdentity(String namespace) => namespace.toLowerCase();

  @override
  Future<List<String>> keys({String namespace = 'default'}) =>
      _delegate.keys(namespace: _mapped(namespace));

  @override
  Future<Object?> get({String namespace = 'default', required String key}) =>
      _delegate.get(namespace: _mapped(namespace), key: key);

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) => _delegate.set(namespace: _mapped(namespace), key: key, value: value);

  @override
  Future<bool> delete({String namespace = 'default', required String key}) =>
      _delegate.delete(namespace: _mapped(namespace), key: key);

  @override
  Future<Map<String, Object>> getAll({String namespace = 'default'}) =>
      _delegate.getAll(namespace: _mapped(namespace));
}

Future<HttpServer> _serve(Handler handler) =>
    shelf_io.serve(handler, InternetAddress.loopbackIPv4, 0);

Future<http.Response> _postJson(
  http.Client client,
  Uri uri,
  Map<String, dynamic> body, {
  String? token,
}) => client.post(
  uri,
  headers: {
    'content-type': 'application/json',
    if (token != null) 'authorization': 'Bearer $token',
  },
  body: jsonEncode(body),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late HiveStoreService restStore;
  late HiveStoreService pluginStore;
  late HiveStoreService peerRestStore;
  late _MappedHiveStore peerPluginStore;
  late PluginStorageOwnershipRegistry ownership;
  late PluginStorageOwnershipRegistry peerOwnership;
  late DataExportHandler localExport;
  late DataExportHandler peerExport;
  late HttpServer localServer;
  late HttpServer peerServer;
  late http.Client client;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('c12-sync-http-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    restStore = HiveStoreService(defaultNamespace: 'kvStore');
    pluginStore = HiveStoreService(defaultNamespace: 'plugins');
    peerRestStore = HiveStoreService(defaultNamespace: 'peerKvStore');
    peerPluginStore = _MappedHiveStore(
      HiveStoreService(defaultNamespace: 'peerPlugins'),
    );
    await restStore.initialize();
    await pluginStore.initialize();
    await peerRestStore.initialize();
    await peerPluginStore.initialize();
    ownership = PluginStorageOwnershipRegistry(
      namespaceIdentity: pluginStore.namespaceIdentity,
      preferencesKey: 'c12.local.ownership',
    );
    peerOwnership = PluginStorageOwnershipRegistry(
      namespaceIdentity: peerPluginStore.namespaceIdentity,
      preferencesKey: 'c12.peer.ownership',
    );
    await ownership.initialize();
    await peerOwnership.initialize();
    await ownership.registerExplicit(pluginId: 'Default', namespace: 'Default');
    await peerOwnership.registerExplicit(
      pluginId: 'Default',
      namespace: 'Default',
    );
    client = HttpOverrides.runZoned(
      () => IOClient(HttpClient()),
      createHttpClient: (context) =>
          _RealHttpOverrides().createHttpClient(context),
    );
  });

  tearDown(() async {
    client.close();
    await localServer.close(force: true);
    await peerServer.close(force: true);
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> startServers() async {
    final ordinary = _OrdinarySection('remote-ordinary');
    peerExport = DataExportHandler(
      sections: [
        KvStoreExportSection(
          store: peerRestStore,
          pluginStore: peerPluginStore,
          ownership: peerOwnership,
          coordinator: StorageOperationCoordinator(),
        ),
        ordinary,
      ],
      tempDirParent: root,
    );
    final peerRouter = Router().plus;
    peerExport.addRoutes(peerRouter);
    final peerPipeline = const Pipeline()
        .addMiddleware(
          extensionManagementAuthMiddleware(
            null,
            requireExtensionManagementAuthorization: () async => false,
          ),
        )
        .addHandler(peerRouter.call);
    peerServer = await _serve(peerPipeline);

    localExport = DataExportHandler(
      sections: [
        KvStoreExportSection(
          store: restStore,
          pluginStore: pluginStore,
          ownership: ownership,
          coordinator: StorageOperationCoordinator(),
        ),
        _OrdinarySection('local-ordinary'),
      ],
      tempDirParent: root,
    );
    final tokens = ProxyTokenService()
      ..registerToken(
        _validToken,
        const ProxyCaller(
          id: 'api:c12-local',
          scopes: {ProxyTokenService.scopeExtensionsManage},
        ),
      )
      ..registerToken(
        _wrongScopeToken,
        const ProxyCaller(id: 'api:c12-wrong-scope', scopes: {}),
      );
    final sync = DataSyncHandler(
      exportHandler: localExport,
      httpClient: client,
    );
    final localRouter = Router().plus;
    sync.addRoutes(localRouter);
    final guarded = const Pipeline()
        .addMiddleware(
          extensionManagementAuthMiddleware(
            tokens,
            requireExtensionManagementAuthorization: () async => true,
          ),
        )
        .addHandler(localRouter.call);
    localServer = await _serve(guarded);
  }

  Future<Map<String, dynamic>> sync({
    required String mode,
    String? token,
    Uri? target,
  }) async {
    final response = await _postJson(
      client,
      Uri.parse('http://127.0.0.1:${localServer.port}/api/v1/data/sync'),
      {
        'target': (target ?? Uri.parse('http://127.0.0.1:${peerServer.port}'))
            .toString(),
        'mode': mode,
        'onConflict': 'overwrite',
      },
      token: token,
    );
    final body = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    body['_httpStatus'] = response.statusCode;
    return body;
  }

  group('real loopback HTTP sync authorization', () {
    test('pull and two_way enforce the complete credential matrix', () async {
      await pluginStore.set(namespace: 'Default', key: 'secret', value: 'old');
      await peerPluginStore.set(
        namespace: 'Default',
        key: 'secret',
        value: 'remote-secret',
      );
      await peerRestStore.set(
        namespace: 'control',
        key: 'value',
        value: 'remote-ordinary',
      );
      await startServers();

      final cases = <({String name, String? token, bool authorized})>[
        (name: 'missing', token: null, authorized: false),
        (name: 'invalid', token: 'c12-invalid-token', authorized: false),
        (name: 'wrong-scope', token: _wrongScopeToken, authorized: false),
        (name: 'valid', token: _validToken, authorized: true),
      ];
      for (final mode in ['pull', 'two_way']) {
        for (final fixture in cases) {
          await pluginStore.set(
            namespace: 'Default',
            key: 'secret',
            value: 'old',
          );
          await restStore.set(
            namespace: 'control',
            key: 'value',
            value: 'old-ordinary',
          );
          final body = await sync(mode: mode, token: fixture.token);
          // two_way also pushes, so protected mode refuses it up front.
          final expectedStatus = fixture.authorized
              ? 200
              : mode == 'pull'
              ? 502
              : fixture.name == 'wrong-scope'
              ? 403
              : 401;
          expect(
            body['_httpStatus'],
            expectedStatus,
            reason: '$mode/${fixture.name}: $body',
          );
          expect(
            await Hive.box('default').get('secret'),
            fixture.authorized ? 'remote-secret' : 'old',
            reason: '$mode/${fixture.name} mutated protected Hive storage',
          );
          if (fixture.authorized) {
            expect(body['phases']['pull']['status'], 'complete');
            expect(body['pull']['ordinary']['status'], 'complete');
          }
          if (!fixture.authorized && mode == 'pull') {
            expect(body['complete'], isFalse);
          }
          if (!fixture.authorized && mode == 'two_way') {
            expect(body['phases'], isNull, reason: '$mode/${fixture.name}');
            expect(body['remedy'], isA<String>());
          }
        }
      }
    });

    test('generated alias archive authorizes Default but ordinary legacy archive does not need it', () async {
      await pluginStore.set(namespace: 'Default', key: 'secret', value: 'old');
      await startServers();
      final aliasExport = DataExportHandler(
        sections: [
          _FixtureStoreSection({
            'namespaces': {
              'DEFAULT': {'secret': 'alias-secret'},
            },
            'ownership': [
              {'pluginId': 'Default', 'namespace': 'DEFAULT'},
            ],
          }),
          _OrdinarySection('alias-ordinary'),
        ],
        tempDirParent: root,
      );
      final aliasRouter = Router().plus;
      aliasExport.addRoutes(aliasRouter);
      final aliasServer = await _serve(aliasRouter.call);
      addTearDown(() => aliasServer.close(force: true));

      final alias = await sync(
        mode: 'pull',
        token: _validToken,
        target: Uri.parse('http://127.0.0.1:${aliasServer.port}'),
      );
      expect(alias['_httpStatus'], 200, reason: '$alias');
      expect(await Hive.box('default').get('secret'), 'alias-secret');

      final ordinaryExport = DataExportHandler(
        sections: [
          _FixtureStoreSection({
            'namespaces': {
              'kvStore': {'control': 'legacy-control'},
            },
          }),
          _OrdinarySection('legacy-ordinary'),
        ],
        tempDirParent: root,
      );
      final ordinaryRouter = Router().plus;
      ordinaryExport.addRoutes(ordinaryRouter);
      final ordinaryServer = await _serve(ordinaryRouter.call);
      addTearDown(() => ordinaryServer.close(force: true));
      await pluginStore.set(
        namespace: 'Default',
        key: 'secret',
        value: 'alias-secret',
      );
      final ordinary = await sync(
        mode: 'pull',
        target: Uri.parse('http://127.0.0.1:${ordinaryServer.port}'),
      );
      expect(ordinary['_httpStatus'], 200, reason: '$ordinary');
      expect(
        await restStore.get(namespace: 'kvStore', key: 'control'),
        'legacy-control',
      );
      expect(await Hive.box('default').get('secret'), 'alias-secret');
    });

    test('valid credentials still reject reserved and conflicting ownership claims', () async {
      await pluginStore.set(namespace: 'Default', key: 'secret', value: 'old');
      await startServers();
      final invalidPayloads = [
        {
          'namespaces': {
            'credentials': {'secret': 'must-not-import'},
          },
          'ownership': [
            {'pluginId': 'credentials', 'namespace': 'credentials'},
          ],
        },
        {
          'namespaces': {
            'default': {'secret': 'must-not-import'},
          },
          'ownership': [
            {'pluginId': 'Default', 'namespace': 'default'},
            {'pluginId': 'Other', 'namespace': 'default'},
          ],
        },
      ];
      for (final payload in invalidPayloads) {
        final invalidExport = DataExportHandler(
          sections: [
            _FixtureStoreSection(payload),
            _OrdinarySection('invalid-ordinary'),
          ],
          tempDirParent: root,
        );
        final router = Router().plus;
        invalidExport.addRoutes(router);
        final server = await _serve(router.call);
        try {
          final result = await sync(
            mode: 'pull',
            token: _validToken,
            target: Uri.parse('http://127.0.0.1:${server.port}'),
          );
          expect(result['_httpStatus'], 502, reason: '$result');
          expect(result['complete'], isFalse);
          expect(await Hive.box('default').get('secret'), 'old');
        } finally {
          await server.close(force: true);
        }
      }
    });
  });
}
