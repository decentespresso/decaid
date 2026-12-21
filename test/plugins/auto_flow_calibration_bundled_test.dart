import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = 'auto-flow-cal.reaplugin';
const _manifestAsset = 'assets/plugins/$_id/manifest.json';
const _scriptAsset = 'assets/plugins/$_id/plugin.js';
const _profileHash = 'profile:0123456789abcdef0123';
const _profile = {
  'title': 'Default',
  'version': 1,
  'steps': [
    {'name': 'preinfusion', 'duration': 5},
    {'name': 'extraction', 'duration': 25},
  ],
};

class _TrackingStore extends HiveStoreService {
  _TrackingStore() : super(defaultNamespace: 'plugins');

  int calibrationWrites = 0;

  static Future<_TrackingStore> open() async {
    final store = _TrackingStore();
    await store.initialize();
    return store;
  }

  @override
  Future<void> set({
    String? namespace,
    required String key,
    required Object value,
  }) {
    if (namespace == _id && key == 'calibration-v2') calibrationWrites++;
    return super.set(namespace: namespace, key: key, value: value);
  }
}

class _Redirect8080 extends HttpOverrides {
  _Redirect8080(this.port);

  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if ((uri.host == 'localhost' || uri.host == '127.0.0.1') &&
          uri.port == 8080) {
        return Socket.startConnect(InternetAddress.loopbackIPv4, port);
      }
      throw StateError('Unexpected connection to $uri');
    };
    return client;
  }
}

class _HostRequest {
  const _HostRequest(this.method, this.path, this.body);

  final String method;
  final String path;
  final String body;
}

class _HostApi {
  _HostApi._(this.server);

  final HttpServer server;
  final requests = <_HostRequest>[];
  final calibrationWrites = <Map<String, dynamic>>[];
  final _info = {'model': 'DE1Pro', 'serialNumber': '6262', 'version': '1293'};
  var flowMultiplier = 1.0;

  int get port => server.port;

  List<_HostRequest> get nonGetRequests =>
      requests.where((request) => request.method != 'GET').toList();

  List<_HostRequest> get calibrationReads => requests
      .where(
        (request) =>
            request.method == 'GET' &&
            request.path == '/api/v1/machine/calibration',
      )
      .toList();

  static Future<_HostApi> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _HostApi._(server);
    server.listen((request) => unawaited(fixture._handle(request)));
    return fixture;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final body = await utf8.decoder.bind(request).join();
      final path = request.uri.path;
      requests.add(_HostRequest(request.method, path, body));
      if (path == '/api/v1/devices' && request.method == 'GET') {
        _json(request.response, [
          {
            'id': 'device-1',
            'type': 'machine',
            'available': true,
            'state': 'connected',
          },
        ]);
      } else if (path == '/api/v1/machine/info' && request.method == 'GET') {
        _json(request.response, _info);
      } else if (path == '/api/v1/workflow' && request.method == 'GET') {
        _json(request.response, {
          'profile': _profile,
          'profileHash': _profileHash,
        });
      } else if (path == '/api/v1/machine/state' && request.method == 'GET') {
        _json(request.response, {
          'state': {'state': 'idle', 'substate': 'idle'},
        });
      } else if (path == '/api/v1/machine/calibration') {
        if (request.method == 'GET') {
          _json(request.response, {'flowMultiplier': flowMultiplier});
        } else if (request.method == 'POST') {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          final value = decoded['flowMultiplier'];
          if (value is num) flowMultiplier = value.toDouble();
          calibrationWrites.add(decoded);
          _json(request.response, {});
        }
      } else if (path == '/api/v1/shots' && request.method == 'GET') {
        _json(request.response, []);
      } else {
        request.response.statusCode = HttpStatus.notFound;
        _json(request.response, {});
      }
      request.response.persistentConnection = false;
      await request.response.close();
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  static void _json(HttpResponse response, Object? value) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(value));
  }

  Future<void> close() => server.close(force: true);
}

String _calibrationSnapshot() {
  const expected = 1.05;
  const autoHash = 'profile:fedcba9876543210fedc';
  final at = DateTime.utc(2026).toIso8601String();
  return jsonEncode({
    'version': 2,
    'machines': {
      's:6262': {
        'baseline': 1.0,
        'expected': expected,
        'highWater': 1,
        'consumed': <String>['shot-0'],
        'overrides': {},
        'manual': {},
        'legacyResolved': {},
        'programs': {
          'p:test-profile': {'target': expected, 'applied': expected},
        },
        'bindings': {
          _profileHash: {'value': expected, 'title': 'Default', 'at': at},
        },
        'remembered': {
          _profileHash: {'value': expected, 'title': 'Default', 'at': at},
        },
        'identityResolved': {
          _profileHash: {'mode': 'manual', 'at': at},
          autoHash: {'mode': 'auto', 'at': at},
        },
      },
      's:7272': {
        'baseline': 0.99,
        'expected': 1.02,
        'highWater': 7,
        'consumed': ['shot-7'],
        'programs': {
          'p:other-profile': {'target': 1.02, 'applied': 1.02},
        },
        'overrides': {},
        'manual': {},
        'bindings': {},
        'remembered': {
          _profileHash: {'value': 1.03, 'title': 'Default', 'at': at},
        },
        'legacyResolved': {},
        'identityResolved': {
          _profileHash: {'mode': 'auto', 'at': at},
        },
      },
    },
    'pending': {
      'serial': '6262',
      'model': 'DE1Pro',
      'key': 'p:test-profile',
      'hash': _profileHash,
      'shotId': 'shot-1',
      'expected': 1.0,
      'command': expected,
      'kind': 'manual',
    },
  });
}

class _Harness {
  _Harness._(this.tempDir, this.store, this.host, this.previous);

  final Directory tempDir;
  _TrackingStore store;
  final _HostApi host;
  final HttpOverrides? previous;
  late PluginLoaderService loader;
  late StreamSubscription<Map<String, dynamic>> _emits;
  var _requestNumber = 0;

  Directory get pluginsDir => Directory('${tempDir.path}/plugins');

  static Future<_Harness> start({
    Map<String, Object> initialPrefs = const {},
    void Function(Directory pluginsDir)? seedFiles,
    String? calibrationSnapshot,
  }) async {
    SharedPreferences.setMockInitialValues(initialPrefs);
    final tempDir = Directory.systemTemp.createTempSync('auto_flow_cal');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => tempDir.path,
    );
    rootBundle.evict(_manifestAsset);
    rootBundle.evict(_scriptAsset);
    final manifestText = File(_manifestAsset).readAsStringSync();
    final scriptText = File(_scriptAsset).readAsStringSync();
    final manifestBytes = Uint8List.fromList(utf8.encode(manifestText));
    final scriptBytes = Uint8List.fromList(utf8.encode(scriptText));
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final key = const StringCodec().decodeMessage(message);
      if (key == _manifestAsset) return ByteData.sublistView(manifestBytes);
      if (key == _scriptAsset) return ByteData.sublistView(scriptBytes);
      return null;
    });
    seedFiles?.call(Directory('${tempDir.path}/plugins'));
    Hive.init(tempDir.path);
    if (calibrationSnapshot != null) {
      final installed = await _TrackingStore.open();
      await installed.set(
        namespace: _id,
        key: 'calibration-v2',
        value: jsonDecode(calibrationSnapshot),
      );
      await Hive.close();
    }
    final store = await _TrackingStore.open();
    final host = await _HostApi.start();
    final previous = HttpOverrides.current;
    HttpOverrides.global = _Redirect8080(host.port);
    final harness = _Harness._(tempDir, store, host, previous);
    await harness._initializeLoader();
    return harness;
  }

  PluginManager get pluginManager => loader.pluginManager;

  Future<void> _initializeLoader() async {
    loader = PluginLoaderService(kvStore: store);
    loader.pluginManager.hostApiPort = () => host.port;
    await loader.initialize();
    _emits = pluginManager.emitStream.listen((_) {});
  }

  Future<void> restart() async {
    await _emits.cancel();
    await loader.dispose();
    await Hive.close();
    store = await _TrackingStore.open();
    SharedPreferences.resetStatic();
    _requestNumber = 0;
    await _initializeLoader();
  }

  Future<Map<String, dynamic>> request(
    String endpoint, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final requestId = 'request-${++_requestNumber}';
    final response = pluginManager.registerPendingHttp(_id, requestId);
    pluginManager.dispatchEvent(_id, 'httpRequest', {
      'requestId': requestId,
      'endpoint': endpoint,
      'method': method,
      'headers': <String, String>{},
      'body': body,
      'query': <String, String>{},
    });
    return response.timeout(const Duration(seconds: 10));
  }

  Future<Map<String, dynamic>> status() async {
    final response = await request('status');
    return jsonDecode(response['body'] as String) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> view() async {
    final response = await request('view');
    return jsonDecode(response['body'] as String) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> applyManual(Map<String, dynamic> status) async {
    final response = await request(
      'mode',
      method: 'POST',
      body: {
        'mode': 'manual',
        'value': 1.05,
        'profileKey': status['profile']?['key'],
        'context': status['context'],
      },
    );
    return {
      'status': response['status'],
      'body': jsonDecode(response['body'] as String),
    };
  }

  Future<Map<String, dynamic>> waitForStatus(
    bool Function(Map<String, dynamic> status) predicate,
    String description,
  ) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    Map<String, dynamic>? latest;
    while (DateTime.now().isBefore(deadline)) {
      latest = await status();
      if (predicate(latest)) return latest;
      await Future<void>.delayed(Duration.zero);
    }
    fail('Timed out waiting for $description; last status: $latest');
  }

  Future<void> dispose() async {
    try {
      await _emits.cancel();
    } catch (_) {}
    try {
      await loader.dispose();
    } catch (_) {}
    await Hive.close();
    await host.close();
    HttpOverrides.global = previous;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    messenger.setMockMessageHandler('flutter/assets', null);
    rootBundle.evict(_manifestAsset);
    rootBundle.evict(_scriptAsset);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

String _installedManifest(String version) => jsonEncode({
  'id': _id,
  'name': 'Auto Flow Calibration',
  'author': 'Decent',
  'description': 'Installed test copy',
  'version': version,
  'apiVersion': 1,
  'permissions': [
    'log',
    'api',
    'emit',
    'pluginStorage',
    'events.workflow',
    'events.shots',
    'events.machine',
  ],
  'settings': {
    'Enabled': {
      'type': 'boolean',
      'label': 'Enable flow calibration',
      'default': false,
    },
  },
  'api': [
    {'id': 'status', 'type': 'http', 'data': {}},
    {'id': 'skin', 'type': 'http', 'data': {}},
    {'id': 'ui', 'type': 'http', 'data': {}},
    {'id': 'view', 'type': 'http', 'data': {}},
    {'id': 'mode', 'type': 'http', 'data': {}},
    {'id': 'recover', 'type': 'http', 'data': {}},
    {'id': 'changed', 'type': 'websocket', 'data': {}},
  ],
});

void _writeInstalled(Directory pluginsDir, String version, String script) {
  final dir = Directory('${pluginsDir.path}/$_id')..createSync(recursive: true);
  File('${dir.path}/manifest.json')
      .writeAsStringSync(_installedManifest(version));
  File('${dir.path}/plugin.js').writeAsStringSync(script);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fresh install copies, auto-loads and keeps calibration disabled with '
      'no writes across restart', () async {
    final harness = await _Harness.start();
    addTearDown(harness.dispose);

    expect(harness.loader.getPluginManifest(_id)?.version, '2.1.1');
    expect(harness.loader.isPluginLoaded(_id), isTrue);
    expect(await harness.loader.shouldAutoLoad(_id), isTrue);
    expect(harness.loader.machineControlGranted(_id), isFalse);
    expect(await harness.loader.pluginSettings(_id), isEmpty);
    expect(
      File('${harness.pluginsDir.path}/$_id/manifest.json').readAsStringSync(),
      File(_manifestAsset).readAsStringSync(),
    );
    expect(
      File('${harness.pluginsDir.path}/$_id/plugin.js').readAsStringSync(),
      File(_scriptAsset).readAsStringSync(),
    );

    final initial = await harness.status();
    expect(initial['enabled'], isFalse);
    expect(initial['calibrationWritesAllowed'], isFalse);
    final disabled = await harness.applyManual(initial);
    expect(disabled['status'], 409);
    expect(disabled['body']['error'], 'controls_unavailable');
    expect(initial['plugin'], {'id': _id, 'version': '2.1.1'});

    harness.pluginManager.dispatchEvent(_id, 'stateUpdate', {
      'state': {'state': 'idle', 'substate': 'idle'},
    });
    harness.pluginManager.dispatchEvent(_id, 'workflowUpdated', {
      'profile': _profile,
      'profileHash': _profileHash,
    });
    final ui = await harness.request('ui');
    expect(ui['status'], 200);
    expect(ui['body'], contains('Enable flow calibration'));
    expect((await harness.view())['mode'], 'Calibration is off');
    expect(harness.host.calibrationReads, isNotEmpty);
    expect(harness.host.nonGetRequests, isEmpty);
    expect(harness.host.calibrationWrites, isEmpty);
    expect(harness.store.calibrationWrites, 0);

    await harness.restart();
    expect(harness.loader.getPluginManifest(_id)?.version, '2.1.1');
    expect(harness.loader.isPluginLoaded(_id), isTrue);
    expect((await harness.status())['enabled'], isFalse);
    expect(harness.host.calibrationWrites, isEmpty);
    expect(harness.store.calibrationWrites, 0);
  });

  test('explicit machine-control and calibration opt-ins enable the existing '
      'Manual functionality without a scale', () async {
    final harness = await _Harness.start();
    addTearDown(harness.dispose);
    expect(harness.loader.machineControlGranted(_id), isFalse);

    await harness.loader.setMachineControlGrant(_id, true);
    expect(harness.loader.machineControlGranted(_id), isTrue);
    expect((await harness.view())['mode'], 'Calibration is off');
    final disabled = await harness.applyManual(await harness.status());
    expect(disabled['status'], 409);
    expect(disabled['body']['error'], 'controls_unavailable');
    expect(harness.host.nonGetRequests, isEmpty);
    await harness.loader.savePluginSettings(_id, {'Enabled': true});

    final ready = await harness.waitForStatus(
      (status) => status['ready'] == true,
      'plugin ready after enabling calibration',
    );
    expect(ready['enabled'], isTrue);
    expect(ready['calibrationWritesAllowed'], isTrue);
    expect(ready['target'], {'model': 'DE1Pro', 'serial': '6262'});
    expect(harness.host.calibrationWrites, isEmpty);

    final result = await harness.applyManual(ready);
    expect(result['status'], 200);
    expect(result['body']['saved'], isTrue);
    expect(harness.host.calibrationWrites, [
      {'flowMultiplier': 1.05},
    ]);
    expect(harness.host.flowMultiplier, 1.05);
    expect(
      harness.host.requests.where((request) => request.path.contains('scale')),
      isEmpty,
    );

    final stored =
        await harness.store.get(namespace: _id, key: 'calibration-v2') as Map;
    expect((stored['machines'] as Map)['s:6262']['expected'], 1.05);
    expect(stored['pending'], isNull);
    final after = await harness.view();
    expect(after['mode'], 'Manual — keep ×1.050');
    expect(after['value'], 1.05);
  });

  test('calibration enabled without machine control cannot write', () async {
    final harness = await _Harness.start();
    addTearDown(harness.dispose);
    await harness.loader.savePluginSettings(_id, {'Enabled': true});
    final ready = await harness.waitForStatus(
      (status) => status['canSetMode'] == true,
      'Manual controls available without a machine grant',
    );
    expect(ready['enabled'], isTrue);
    expect(harness.loader.machineControlGranted(_id), isFalse);

    final denied = await harness.applyManual(ready);
    expect(denied['status'], 503);
    expect(denied['body']['error'], 'write_outcome_unresolved');
    final notices = harness.pluginManager.notifications;
    await notices.settled;
    expect(
      notices.value
          .where((notice) => notice.sourceId == _id)
          .map((notice) => notice.id),
      contains(machineControlNoticeId),
    );
    expect(harness.host.nonGetRequests, isEmpty);
    expect(harness.host.flowMultiplier, 1.0);
  });

  for (final (version, granted) in [
    ('2.1.1', true),
    ('2.1.0', true),
    ('2.1.0', false),
  ]) {
    test(
      'transfer of Auto Flow $version with grant $granted only notifies on grant loss',
      () async {
        final replaced = version == '2.1.0';
        final harness = await _Harness.start(
          initialPrefs: {'plugin.machineControl.$_id': granted},
          seedFiles: (pluginsDir) {
            _writeInstalled(
              pluginsDir,
              version,
              replaced ? '// old' : File(_scriptAsset).readAsStringSync(),
            );
            File('${pluginsDir.path}/$_id/.rea_source.json').writeAsStringSync(
              jsonEncode({
                'kind': 'github_release',
                'repo': 'tadelv/decaid-de1-autocal-plugin',
                'releaseTag': 'v$version',
                'installedAt': DateTime(2026).toIso8601String(),
              }),
            );
          },
        );
        addTearDown(harness.dispose);
        final source = File('${harness.pluginsDir.path}/$_id/.rea_source.json');
        expect(
          jsonDecode(source.readAsStringSync())['repo'],
          'decentespresso/decaid-de1-autocal-plugin',
        );
        expect(harness.loader.machineControlGranted(_id), granted && !replaced);
        final notices = harness.pluginManager.notifications;
        await notices.settled;
        final prompts = notices.value.where(
          (n) => n.sourceId == _id && n.id == machineControlNoticeId,
        );
        if (granted && replaced) {
          expect(prompts.single.message, contains('Allow machine control'));
          expect(notices.isConfirmed(prompts.single), isTrue);
          expect(prompts.single.actions, isEmpty);
          await harness.loader.setMachineControlGrant(_id, true);
          expect(
            notices.value.where((n) => n.id == machineControlNoticeId),
            isEmpty,
          );
        } else {
          expect(prompts, isEmpty);
        }
        await harness.restart();
        expect(harness.loader.machineControlGranted(_id), granted);
        expect(harness.pluginManager.notifications.value, isEmpty);
        expect(harness.host.nonGetRequests, isEmpty);
      },
    );
  }

  test('an explicit Auto Flow branch is not a transferred release', () async {
    const repo = 'tadelv/decaid-de1-autocal-plugin';
    final harness = await _Harness.start(
      seedFiles: (pluginsDir) {
        _writeInstalled(
          pluginsDir,
          '2.1.1',
          File(_scriptAsset).readAsStringSync(),
        );
        File('${pluginsDir.path}/$_id/.rea_source.json').writeAsStringSync(
          jsonEncode({
            'kind': 'github_branch',
            'repo': repo,
            'branch': 'dev',
            'installedAt': DateTime(2026).toIso8601String(),
          }),
        );
      },
    );
    addTearDown(harness.dispose);
    final source = File('${harness.pluginsDir.path}/$_id/.rea_source.json');
    expect(jsonDecode(source.readAsStringSync())['repo'], repo);
  });

  for (final autoLoad in [false, true]) {
    test('upgrade preserves calibration and outstanding intent across restart '
        'with auto-load $autoLoad', () async {
      final snapshot = _calibrationSnapshot();
      final harness = await _Harness.start(
        initialPrefs: {
          'plugin.autoload.$_id': autoLoad,
          'plugin.settings.$_id': jsonEncode({'Enabled': true}),
          'plugin.machineControl.$_id': true,
        },
        seedFiles: (pluginsDir) {
          _writeInstalled(pluginsDir, '2.1.0', '// older installed script\n');
        },
        calibrationSnapshot: snapshot,
      );
      addTearDown(harness.dispose);

      Future<void> verifyUpgrade() async {
        expect(harness.loader.getPluginManifest(_id)?.version, '2.1.1');
        expect(await harness.loader.shouldAutoLoad(_id), autoLoad);
        expect(harness.loader.isPluginLoaded(_id), autoLoad);
        expect(
          await harness.loader.pluginSettings(_id),
          containsPair('Enabled', true),
        );
        final expected = jsonDecode(snapshot);
        if (autoLoad) {
          final status = await harness.waitForStatus(
            (status) => status['held'] != null || status['ready'] == true,
            'plugin to inspect the outstanding intent',
          );
          expect(status['enabled'], isTrue);
          expect(status['held'], 'unresolved_write_intent');
          expect(status['unresolvedIntent'], expected['pending']);
          expect(status['machines'], expected['machines']);
        }
        expect(
          await harness.store.get(namespace: _id, key: 'calibration-v2'),
          expected,
        );
        expect(harness.store.calibrationWrites, 0);
        expect(harness.host.nonGetRequests, isEmpty);
        expect(harness.host.flowMultiplier, 1.0);
      }

      expect(
        File('${harness.pluginsDir.path}/$_id/plugin.js').readAsStringSync(),
        File(_scriptAsset).readAsStringSync(),
      );
      expect(
        harness.pluginsDir
            .listSync()
            .map((entry) => p.basename(entry.path))
            .where((name) => name.contains(_id)),
        [_id],
      );
      await verifyUpgrade();
      final previousStore = harness.store;
      await harness.restart();
      expect(harness.store, isNot(same(previousStore)));
      await verifyUpgrade();
    });
  }

  for (final installedVersion in ['2.1.1', '2.2.0']) {
    test(
      'installed $installedVersion is not overwritten by the bundled copy',
      () async {
        final snapshot = _calibrationSnapshot();
        final script = '// installed $installedVersion\n';
        final harness = await _Harness.start(
          initialPrefs: {'plugin.autoload.$_id': false},
          seedFiles: (pluginsDir) {
            _writeInstalled(pluginsDir, installedVersion, script);
          },
          calibrationSnapshot: snapshot,
        );
        addTearDown(harness.dispose);

        expect(
          harness.loader.getPluginManifest(_id)?.version,
          installedVersion,
        );
        expect(
          File('${harness.pluginsDir.path}/$_id/plugin.js').readAsStringSync(),
          script,
        );
        expect(
          jsonEncode(
            await harness.store.get(namespace: _id, key: 'calibration-v2'),
          ),
          snapshot,
        );
        expect(harness.host.nonGetRequests, isEmpty);

        await harness.restart();
        expect(
          harness.loader.getPluginManifest(_id)?.version,
          installedVersion,
        );
        expect(
          jsonEncode(
            await harness.store.get(namespace: _id, key: 'calibration-v2'),
          ),
          snapshot,
        );
        expect(harness.host.nonGetRequests, isEmpty);
      },
    );
  }
}
