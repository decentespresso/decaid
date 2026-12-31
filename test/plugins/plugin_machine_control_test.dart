import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/webserver/api_listener.dart';
import 'package:shelf/shelf.dart' as shelf;

import 'plugin_test_helpers.dart';

void main() {
  late HttpServer api;
  late PluginManager manager;
  late List<String> hits;
  late Set<String> granted;
  late StreamController<String> frames;

  setUp(() async {
    hits = [];
    granted = {};
    frames = StreamController<String>();
    api = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    api.listen((request) async {
      hits.add('${request.method} ${request.uri.path}');
      if (request.uri.path == '/hop') {
        request.response
          ..statusCode = HttpStatus.found
          ..persistentConnection = false
          ..headers.set('location', '/ws/v1/machine/raw');
        await request.response.close();
        return;
      }
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((frame) => frames.add('$frame'));
        return;
      }
      await request.drain<void>();
      request.response.write('{}');
      await request.response.close();
    });
    manager = PluginManager(
      kvStore: FakeKeyValueStoreService(),
      hostApiPort: () => api.port,
      fetchTimeout: const Duration(seconds: 5),
    )..machineControlGranted = granted.contains;
  });

  tearDown(() async {
    await manager.dispose();
    await api.close(force: true);
  });

  Future<Object?> run(
    String id,
    String jsBody, {
    Set<PluginPermissions> permissions = const {
      PluginPermissions.api,
      PluginPermissions.emit,
    },
  }) async {
    final result = Completer<Object?>();
    final sub = manager.emitStream.listen((event) {
      if (event['pluginId'] == id && !result.isCompleted) {
        result.complete(event['payload']);
      }
    });
    addTearDown(sub.cancel);
    await manager.loadPlugin(
      id: id,
      manifest: testManifest(id, permissions: permissions),
      settings: {},
      jsCode:
          '''
        function createPlugin(host) {
          const report = (value) => host.emit("result", value);
          const fail = (e) => report({ error: String(e && e.message || e) });
          return { id: "$id", onLoad() { $jsBody } };
        }
      ''',
    );
    return result.future.timeout(const Duration(seconds: 10));
  }

  Future<Object?> fetchAs(
    String id,
    String method,
    String path, {
    String host = '127.0.0.1',
    int? port,
  }) => run(
    id,
    'fetch("http://$host:${port ?? api.port}$path", { method: "$method" })'
    '.then((r) => r.text().then((t) => report({ status: r.status, '
    'body: t ? JSON.parse(t) : null })), fail);',
  );

  test('machine writes need the user grant', () async {
    var n = 0;
    for (final (method, path) in [
      ('PUT', '/api/v1/machine/state/espresso'),
      ('POST', '/api/v1/machine/settings'),
      ('POST', '/API/v1/machine/settings/advanced'),
      ('POST', '/api/v1/./machine/calibration'),
      ('POST', '/api/v1//machine/profile'),
      ('POST', '/api/v1/%6dachine/shotSettings'),
      ('DELETE', '/api/v1/machine/settings/reset'),
    ]) {
      final result = await fetchAs('writer${n++}.plugin', method, path);
      expect(result, {
        'status': 403,
        'body': {
          'error': allOf(
            contains('not allowed to control the machine'),
            contains('only on the device running Decaid'),
          ),
          'code': 'machine_control_not_granted',
        },
      }, reason: '$method $path');
    }
    for (final host in ['localhost', '0.0.0.0']) {
      final result = await fetchAs(
        'named${n++}.plugin',
        'PUT',
        '/api/v1/machine/state/idle',
        host: host,
      );
      expect((result as Map)['status'], 403, reason: host);
    }
    expect(hits, isEmpty);
  });

  test('a refused plugin raises a notice asking the user', () async {
    await fetchAs('skale.plugin', 'PUT', '/api/v1/machine/state/espresso');
    await manager.notifications.settled;
    final notice = manager.notifications.value.singleWhere(
      (notice) => notice.sourceId == 'skale.plugin',
    );
    expect(notice.id, machineControlNoticeId);
    expect(notice.sourceName, 'skale.plugin');
    expect(notice.namespace, NotificationNamespace.plugin);
    expect(
      notice.actions.single.type,
      NotificationActionType.reviewMachineControl,
    );
    expect(manager.notifications.isConfirmed(notice), isTrue);
    expect(
      notice.message,
      allOf(
        contains('skale.plugin tried to control the machine'),
        contains('on this device open Plugins on the Decaid dashboard'),
        contains('"Allow machine control" on the skale.plugin card'),
        contains('A phone or browser cannot allow it'),
      ),
    );
  });

  test('the notice is raised once per load of the plugin', () async {
    const id = 'nagging.plugin';
    final write =
        'fetch("http://127.0.0.1:${api.port}/api/v1/machine/state/espresso", '
        '{ method: "PUT" })';
    Future<void> load() async {
      final status = await run(
        id,
        'globalThis.writeAgain = () => $write.then((r) => '
        'host.emit("again", r.status)); '
        '$write.then((r) => report(r.status), fail);',
      );
      expect(status, 403);
    }

    List<String> notices() => [
      for (final notice in manager.notifications.value)
        if (notice.sourceId == id) notice.id,
    ];

    await load();
    await manager.notifications.settled;
    expect(notices(), [machineControlNoticeId]);
    await manager.notifications.removeSource(
      NotificationNamespace.plugin,
      id,
      machineControlNoticeId,
    );

    for (var i = 0; i < 3; i++) {
      final again = manager.emitStream.firstWhere(
        (event) => event['pluginId'] == id && event['event'] == 'again',
      );
      manager.jsRealmOf(id).evaluate('writeAgain()');
      expect((await again)['payload'], 403);
    }
    await manager.notifications.settled;
    expect(notices(), isEmpty);

    await load();
    await manager.notifications.settled;
    expect(notices(), [machineControlNoticeId]);
    expect(hits, isEmpty);
  });

  test('the grant is checked for the realm the request came from', () async {
    granted.add('skale.plugin');
    final allowed = await fetchAs(
      'skale.plugin',
      'PUT',
      '/api/v1/machine/state/espresso',
    );
    expect((allowed as Map)['status'], 200);
    expect(hits, ['PUT /api/v1/machine/state/espresso']);

    // A second plugin cannot borrow the grant by naming the granted plugin.
    final borrowed = await run(
      'other.plugin',
      'globalThis.__reaprimePluginHostBridge.fetch("skale.plugin", 1, '
          '"http://127.0.0.1:${api.port}/api/v1/machine/state/idle", '
          '{ method: "PUT" }).then((r) => report({ status: r.status }), fail);',
    );
    expect(borrowed, isNot({'status': 200}));
    final own = await fetchAs(
      'other.plugin2',
      'PUT',
      '/api/v1/machine/state/idle',
    );
    expect((own as Map)['status'], 403);
    expect(hits, ['PUT /api/v1/machine/state/espresso']);
  });

  test('a revoked grant refuses again', () async {
    granted.add('skale.plugin');
    await fetchAs('skale.plugin', 'PUT', '/api/v1/machine/state/espresso');
    granted.remove('skale.plugin');
    await manager.unloadPlugin('skale.plugin');
    final again = await fetchAs(
      'skale.plugin',
      'PUT',
      '/api/v1/machine/state/idle',
    );
    expect((again as Map)['status'], 403);
    expect(hits, ['PUT /api/v1/machine/state/espresso']);
  });

  test(
    'firmware, grants and the raw socket stay refused with the grant',
    () async {
      var n = 0;
      for (final (method, path, error) in [
        ('POST', '/api/v1/machine/firmware', 'firmware'),
        ('POST', '/api/v1/machine/firmware/apply', 'firmware'),
        ('PUT', '/api/v1/plugins/flasher0.plugin/machine-control', 'grants'),
        ('PUT', '/api/v1/plugins/other.plugin/machine-control/', 'grants'),
        ('GET', '/ws/v1/machine/raw', 'raw machine socket'),
      ]) {
        final id = 'flasher${n++}.plugin';
        granted.add(id);
        final result = await fetchAs(id, method, path);
        expect(result, {
          'status': 403,
          'body': {
            'error': contains(error),
            'code': 'machine_control_forbidden',
          },
        }, reason: '$method $path');
      }
      expect(hits, isEmpty);
    },
  );

  test('machine reads and other routes keep working without a grant', () async {
    expect(
      ((await fetchAs('reader.plugin', 'GET', '/api/v1/machine/info'))
          as Map)['status'],
      200,
    );
    expect(
      ((await fetchAs('other.plugin', 'PUT', '/api/v1/workflow'))
          as Map)['status'],
      200,
    );
    expect(hits, ['GET /api/v1/machine/info', 'PUT /api/v1/workflow']);
  });

  test('a server on another port is not the host API', () async {
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => other.close(force: true));
    other.listen((request) async {
      hits.add('other ${request.method} ${request.uri.path}');
      await request.response.close();
    });
    final result = await run(
      'remote.plugin',
      'fetch("http://127.0.0.1:${other.port}/api/v1/machine/state/idle", '
          '{ method: "PUT" }).then((r) => report({ status: r.status }), fail);',
    );
    expect(result, {'status': 200});
    expect(hits, ['other PUT /api/v1/machine/state/idle']);
  });

  test('the check follows the port the API listener bound', () async {
    final listener = ApiListener(
      handler: (request) {
        hits.add('listener ${request.method} /${request.url.path}');
        return shelf.Response.ok('{}');
      },
      port: 0,
    );
    await listener.start();
    addTearDown(listener.stop);
    expect(listener.port, isNot(8080));
    // As startWebServer wires it.
    manager.hostApiPort = () => listener.port;

    final refused = await fetchAs(
      'moved.plugin',
      'PUT',
      '/api/v1/machine/state/espresso',
      port: listener.port,
    );
    expect(
      (refused as Map)['body'],
      containsPair('code', 'machine_control_not_granted'),
    );
    // The former API port is now an ordinary server.
    final reached = await fetchAs(
      'former.plugin',
      'PUT',
      '/api/v1/machine/state/espresso',
    );
    expect((reached as Map)['status'], 200);
    expect(hits, ['PUT /api/v1/machine/state/espresso']);
  });

  test('the host API is recognised over [::1]', () async {
    final HttpServer v6;
    try {
      v6 = await HttpServer.bind(InternetAddress.loopbackIPv6, 0);
    } on SocketException {
      markTestSkipped('No IPv6 loopback; the [::1] case was not exercised');
      return;
    }
    addTearDown(() => v6.close(force: true));
    v6.listen((request) async {
      hits.add('v6 ${request.method} ${request.uri.path}');
      await request.response.close();
    });
    manager.hostApiPort = () => v6.port;

    final result = await fetchAs(
      'six.plugin',
      'PUT',
      '/api/v1/machine/state/espresso',
      host: '[::1]',
      port: v6.port,
    );

    expect(
      (result as Map)['body'],
      containsPair('code', 'machine_control_not_granted'),
    );
    expect(hits, isEmpty);
  });

  test('the host API is recognised on this device\'s LAN address', () async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    final addresses = [
      for (final interface in interfaces) ...interface.addresses,
    ];
    if (addresses.isEmpty) {
      markTestSkipped('No non-loopback IPv4 address; LAN case not exercised');
      return;
    }
    final lan = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    addTearDown(() => lan.close(force: true));
    lan.listen((request) async {
      hits.add('lan ${request.method} ${request.uri.path}');
      await request.response.close();
    });
    manager.hostApiPort = () => lan.port;

    final result = await fetchAs(
      'lan.plugin',
      'PUT',
      '/api/v1/machine/state/espresso',
      host: addresses.first.address,
      port: lan.port,
    );

    expect(
      (result as Map)['body'],
      containsPair('code', 'machine_control_not_granted'),
    );
    expect(hits, isEmpty);
  });

  test('raw TCP to the host API and the raw machine socket are refused', () async {
    granted.addAll(['tcp.plugin', 'ws.plugin', 'wsname.plugin']);
    const transport = {
      PluginPermissions.emit,
      PluginPermissions.networkTcp,
      PluginPermissions.networkWebsocket,
    };
    final tcp = await run(
      'tcp.plugin',
      'host.transport.open({ kind: "tcp", host: "127.0.0.1", port: ${api.port} })'
          '.then(() => report("opened"), (e) => report({ error: e.message, code: e.code }));',
      permissions: transport,
    );
    expect(tcp, {
      'error': contains('raw connections to the host API'),
      'code': 'host_api_forbidden',
    });
    for (final (id, host) in [
      ('ws.plugin', '127.0.0.1'),
      ('wsname.plugin', 'localhost'),
    ]) {
      final ws = await run(
        id,
        'host.transport.open({ kind: "websocket", '
        'url: "ws://$host:${api.port}/ws/v1/machine/raw" })'
        '.then(() => report("opened"), (e) => report({ error: e.message, code: e.code }));',
        permissions: transport,
      );
      expect(ws, {
        'error': contains('raw machine socket'),
        'code': 'machine_control_forbidden',
      }, reason: host);
    }
    expect(hits, isEmpty);
  });

  group('a plugin WebSocket follows no redirect', () {
    const transport = {
      PluginPermissions.emit,
      PluginPermissions.networkWebsocket,
    };

    Future<Object?> openAndSend(String id, String url) => run(
      id,
      'host.transport.open({ kind: "websocket", url: "$url" })'
      '.then((opened) => host.transport.send(opened.handle, '
      '{ type: "text", data: "raw-write" }).then(() => report("opened")), '
      '(e) => report({ error: e.message, code: e.code }));',
      permissions: transport,
    );

    test('from another server to the raw machine socket', () async {
      granted.add('hop.plugin');
      final redirector = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => redirector.close(force: true));
      redirector.listen((request) async {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(
            'location',
            'http://127.0.0.1:${api.port}/ws/v1/machine/raw',
          );
        await request.response.close();
      });

      final result = await openAndSend(
        'hop.plugin',
        'ws://127.0.0.1:${redirector.port}/x',
      );

      expect(result, {'error': contains('not upgraded')});
      expect(hits, isEmpty);
    });

    test('from the host itself to the raw machine socket', () async {
      granted.add('selfhop.plugin');
      final result = await openAndSend(
        'selfhop.plugin',
        'ws://127.0.0.1:${api.port}/hop',
      );

      expect(result, {'error': contains('not upgraded')});
      expect(hits, ['GET /hop']);
    });

    test('while a WebSocket elsewhere on the host still opens', () async {
      final result = await openAndSend(
        'other.plugin',
        'ws://127.0.0.1:${api.port}/ws/v1/plugins/other.plugin/feed',
      );

      expect(result, 'opened');
      expect(await frames.stream.first, 'raw-write');
      expect(hits, ['GET /ws/v1/plugins/other.plugin/feed']);
    });
  });
}
