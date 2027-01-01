import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../plugins/plugin_test_helpers.dart';

class _FakePluginLoaderService extends Fake implements PluginLoaderService {}

PluginManifest _manifest(String id) => PluginManifest.fromJson({
  'id': id,
  'name': 'CSP test',
  'author': 'Test',
  'description': 'Test',
  'version': '1.0.0',
  'apiVersion': 1,
  'permissions': ['api'],
  'api': [
    {'id': 'ui', 'type': 'http', 'data': <String, dynamic>{}},
    {'id': 'data', 'type': 'http', 'data': <String, dynamic>{}},
  ],
  'surfaces': [
    {'id': 'setup', 'role': 'setup', 'endpoint': 'ui'},
  ],
});

Future<Handler> _handler(String id, {String? pluginCsp}) async {
  final manager = PluginManager(kvStore: FakeKeyValueStoreService());
  addTearDown(manager.dispose);
  final headers = pluginCsp == null
      ? "{'Content-Type': 'text/html; charset=utf-8'}"
      : "{'Content-Type': 'text/html; charset=utf-8', "
            "'Content-Security-Policy': ${jsonEncode(pluginCsp)}}";
  await manager.loadPlugin(
    id: id,
    manifest: _manifest(id),
    settings: {},
    jsCode:
        '''
      function createPlugin(host) {
        return {
          id: ${jsonEncode(id)},
          handleHttpRequest: (request) => {
            if (request.endpoint === 'ui') {
              return {
                status: 200,
                headers: $headers,
                body: '<html><body>surface</body></html>'
              };
            }
            return {
              status: 200,
              headers: {'Content-Type': 'application/json'},
              body: JSON.stringify({ok: true})
            };
          }
        };
      }
    ''',
  );
  final app = Router().plus;
  PluginsHandler(
    pluginManager: manager,
    pluginService: _FakePluginLoaderService(),
  ).addRoutes(app);
  return app.call;
}

void main() {
  test('embedded plugin HTML gets host-enforced CSP', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await handler(
      Request(
        'GET',
        Uri.parse(
          'http://localhost:8080/api/v1/plugins/$id/ui'
          '?ui=1&surface=setup&embed=1',
        ),
      ),
    );
    expect(response.statusCode, 200);
    final policy = response.headers['content-security-policy'];
    expect(policy, pluginSurfaceContentSecurityPolicy);
    expect(policy, contains("default-src 'self'"));
    expect(policy, contains("script-src 'self' 'unsafe-inline'"));
    expect(policy, contains("style-src 'self' 'unsafe-inline'"));
    expect(policy, contains("connect-src 'self'"));
    expect(policy, contains("frame-src 'self'"));
    expect(policy, contains("form-action 'self'"));
    expect(policy, contains("object-src 'none'"));
  });

  test('plugin HTML gets host CSP even without embed query', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await handler(
      Request(
        'GET',
        Uri.parse('http://localhost:8080/api/v1/plugins/$id/ui?ui=1'),
      ),
    );
    expect(
      response.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test('a plugin policy is kept and intersected with host CSP', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id, pluginCsp: "script-src 'self'");
    final response = await handler(
      Request(
        'GET',
        Uri.parse(
          'http://localhost:8080/api/v1/plugins/$id/ui'
          '?ui=1&surface=setup&embed=1',
        ),
      ),
    );
    expect(
      response.headers['content-security-policy'],
      "script-src 'self', $pluginSurfaceContentSecurityPolicy",
    );
  });

  test('embedded non-document responses still get host CSP', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await handler(
      Request(
        'GET',
        Uri.parse('http://localhost:8080/api/v1/plugins/$id/data?embed=1'),
      ),
    );
    expect(
      response.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test('non-embedded JSON responses keep their headers', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await handler(
      Request(
        'GET',
        Uri.parse('http://localhost:8080/api/v1/plugins/$id/data'),
      ),
    );
    expect(response.headers['content-security-policy'], isNull);
  });
}
