import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

import 'plugin_test_helpers.dart';

const _binary = [0x00, 0xff, 0xc3, 0x28, 0x80, 0x00, 0x7f, 0xfe, 0x0a, 0x00];

Future<Map<String, dynamic>> _run(
  PluginManager manager, {
  required String id,
  required String jsBody,
}) async {
  final result = Completer<Object?>();
  final sub = manager.emitStream.listen((e) {
    if (e['pluginId'] == id && !result.isCompleted) {
      result.complete(e['payload']);
    }
  });
  addTearDown(sub.cancel);
  await manager.loadPlugin(
    id: id,
    manifest: testManifest(
      id,
      permissions: {PluginPermissions.emit, PluginPermissions.api},
    ),
    settings: {},
    jsCode:
        '''
      function createPlugin(host) {
        const report = (value) => host.emit("result", JSON.stringify(value));
        const fail = (e) => report({
          error: String(e && e.message || e),
          errorName: e && e.name
        });
        return {
          id: "$id",
          onLoad() {
            $jsBody
          }
        };
      }
    ''',
  );
  final payload = await result.future.timeout(const Duration(seconds: 10));
  return jsonDecode(payload as String) as Map<String, dynamic>;
}

Future<void> _serve(HttpRequest request) async {
  switch (request.uri.path) {
    case '/bin':
      request.response.headers.contentType = ContentType.binary;
      request.response.add(_binary);
    case '/big':
      request.response.add(List<int>.filled(65, 0x41));
    default:
      request.response.headers.contentType = ContentType.text;
      request.response.write('héllo');
  }
  await request.response.close();
}

void main() {
  late PluginManager manager;
  late HttpServer server;
  late int requestCount;

  setUp(() async {
    requestCount = 0;
    manager = PluginManager(
      kvStore: FakeKeyValueStoreService(),
      maxFetchResponseBytes: 64,
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      requestCount++;
      _serve(request);
    });
  });

  tearDown(() async {
    await manager.dispose();
    await server.close(force: true);
  });

  String url(String path) => 'http://127.0.0.1:${server.port}$path';

  test('a base64 response round-trips binary bytes exactly', () async {
    final result = await _run(
      manager,
      id: 'binary.plugin',
      jsBody:
          '''
        fetch("${url('/bin')}", { responseType: "base64" })
          .then((r) => r.base64().then((b) => report({ status: r.status, b })), fail);
      ''',
    );
    expect(result['status'], 200);
    expect(base64Decode(result['b'] as String), _binary);
  });

  test('text refuses a base64 response with TypeError', () async {
    final result = await _run(
      manager,
      id: 'misuse.plugin',
      jsBody:
          '''
        fetch("${url('/bin')}", { responseType: "base64" })
          .then((r) => r.text())
          .then(() => report({ ok: true }), fail);
      ''',
    );
    expect(result['error'], contains('base64()'));
    expect(result['errorName'], 'TypeError');
  });

  test('json refuses a base64 response with TypeError', () async {
    final result = await _run(
      manager,
      id: 'json-misuse.plugin',
      jsBody:
          '''
        fetch("${url('/bin')}", { responseType: "base64" })
          .then((r) => r.json())
          .then(() => report({ ok: true }), fail);
      ''',
    );
    expect(result['error'], contains('base64()'));
    expect(result['errorName'], 'TypeError');
  });

  test('host-side JSON refusals stay readable for base64 requests', () async {
    manager.hostApiPort = () => server.port;

    final data = await _run(
      manager,
      id: 'refused-data.plugin',
      jsBody:
          '''
        fetch("${url('/api/v1/data/export')}", { responseType: "base64" })
          .then((r) => r.json().then((body) => report({
            status: r.status,
            code: body.code,
            hasBase64: typeof r.base64
          })), fail);
      ''',
    );
    expect(data, {
      'status': 403,
      'code': 'plugin_data_forbidden',
      'hasBase64': 'undefined',
    });

    final machine = await _run(
      manager,
      id: 'refused-machine.plugin',
      jsBody:
          '''
        fetch("${url('/api/v1/machine/state/espresso')}", {
          method: "PUT",
          responseType: "base64"
        }).then((r) => r.json().then((body) => report({
          status: r.status,
          code: body.code,
          hasBase64: typeof r.base64
        })), fail);
      ''',
    );
    expect(machine, {
      'status': 403,
      'code': 'machine_control_not_granted',
      'hasBase64': 'undefined',
    });
    expect(requestCount, 0);
  });

  test('the response size limit applies to base64 responses', () async {
    final result = await _run(
      manager,
      id: 'big.plugin',
      jsBody:
          '''
        fetch("${url('/big')}", { responseType: "base64" })
          .then(() => report({ ok: true }), fail);
      ''',
    );
    expect(result['error'], contains('maxFetchResponseBytes'));
  });

  test('the default text path is unchanged', () async {
    final result = await _run(
      manager,
      id: 'text.plugin',
      jsBody:
          '''
        fetch("${url('/text')}")
          .then((r) => r.text().then((t) => report({
            t, hasBase64: typeof r.base64
          })), fail);
      ''',
    );
    expect(result, {'t': 'héllo', 'hasBase64': 'undefined'});
  });

  test('responseType text selects the default path', () async {
    final result = await _run(
      manager,
      id: 'explicit-text.plugin',
      jsBody:
          '''
        fetch("${url('/text')}", { responseType: "text" })
          .then((r) => r.text().then((t) => report({ t })), fail);
      ''',
    );
    expect(result, {'t': 'héllo'});
  });

  test('an unknown responseType is rejected before the request', () async {
    final result = await _run(
      manager,
      id: 'unknown.plugin',
      jsBody:
          '''
        fetch("${url('/bin')}", { responseType: "blob" })
          .then(() => report({ ok: true }), fail);
      ''',
    );
    expect(result['error'], contains('responseType'));
    expect(result['error'], contains('"text"'));
    expect(result['error'], contains('"base64"'));
    expect(requestCount, 0);
  });

  for (final (label, expression) in [
    ('NaN', 'NaN'),
    ('Infinity', 'Infinity'),
    ('a function', '() => "base64"'),
    ('a symbol', 'Symbol("base64")'),
    ('null', 'null'),
  ]) {
    test('$label responseType is rejected before the request', () async {
      final result = await _run(
        manager,
        id: 'invalid-type.plugin',
        jsBody:
            '''
          fetch("${url('/bin')}", { responseType: $expression })
            .then(() => report({ ok: true }), fail);
        ''',
      );
      expect(result['error'], contains('responseType'));
      expect(result['error'], contains('"text"'));
      expect(result['error'], contains('"base64"'));
      expect(requestCount, 0);
    });
  }
}
