import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_surface_marker.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../plugins/plugin_test_helpers.dart';

class _FakePluginLoaderService extends Fake implements PluginLoaderService {}

const _executableEndpoints = [
  'ui',
  'xhtml',
  'svg',
  'xml',
  'textxml',
  'unknown',
  'applicationunknown',
  'wildcard',
  'malformed',
  'malformedparam',
  'headerless',
];

PluginManifest _manifest(String id, {required bool hasSurfaces}) =>
    PluginManifest.fromJson({
      'id': id,
      'name': 'CSP test',
      'author': 'Test',
      'description': 'Test',
      'version': '1.0.0',
      'apiVersion': 1,
      'permissions': ['api'],
      'api': [
        for (final endpoint in [
          ..._executableEndpoints,
          'next',
          'policy',
          'prefixpolicy',
          'exactpolicy',
          'data',
        ])
          {'id': endpoint, 'type': 'http', 'data': <String, dynamic>{}},
      ],
      if (hasSurfaces)
        'surfaces': [
          {'id': 'setup', 'role': 'setup', 'endpoint': 'ui'},
        ],
    });

Future<Handler> _handler(String id, {bool hasSurfaces = true}) async {
  final manager = PluginManager(kvStore: FakeKeyValueStoreService());
  addTearDown(manager.dispose);
  await manager.loadPlugin(
    id: id,
    manifest: _manifest(id, hasSurfaces: hasSurfaces),
    settings: {},
    jsCode:
        '''
      function createPlugin(host) {
        return {
          id: ${jsonEncode(id)},
          handleHttpRequest: (request) => {
            if (request.endpoint === 'data') {
              return {
                status: 200,
                headers: {'Content-Type': 'application/json'},
                body: JSON.stringify({ok: true})
              };
            }
            if (request.endpoint === 'headerless') {
              return {
                status: 200,
                body: '<html><body>headerless</body></html>'
              };
            }
            const types = {
              xhtml: 'application/xhtml+xml',
              svg: 'image/svg+xml',
              xml: 'application/xml',
              textxml: 'text/xml',
              unknown: 'unknown/unknown',
              applicationunknown: 'application/unknown',
              wildcard: '*/*',
              malformed: 'invalid',
              malformedparam: 'invalid; charset=utf-8'
            };
            const headers = {
              'Content-Type': types[request.endpoint] || 'text/html; charset=utf-8'
            };
            if (request.endpoint === 'policy') {
              headers['Content-Security-Policy'] = "script-src 'self'";
            }
            if (request.endpoint === 'prefixpolicy') {
              headers['Content-Security-Policy'] =
                'script-src *; ' + ${jsonEncode(pluginSurfaceContentSecurityPolicy)};
            }
            if (request.endpoint === 'exactpolicy') {
              headers['Content-Security-Policy'] =
                ${jsonEncode(pluginSurfaceContentSecurityPolicy)};
            }
            return {
              status: 200,
              headers,
              body: '<html><body>surface</body></html>'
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

Future<Response> _get(
  Handler handler,
  String id,
  String endpoint,
  String query, {
  Map<String, String>? headers,
}) async => handler(
  Request(
    'GET',
    Uri.parse(
      'http://localhost:8080/api/v1/plugins/$id/$endpoint'
      '${query.isEmpty ? '' : '?$query'}',
    ),
    headers: headers,
  ),
);

Future<Handler> _twoPluginHandler() async {
  final manager = PluginManager(kvStore: FakeKeyValueStoreService());
  addTearDown(manager.dispose);
  Future<void> load(String id, {required bool hasSurfaces}) async {
    await manager.loadPlugin(
      id: id,
      manifest: _manifest(id, hasSurfaces: hasSurfaces),
      settings: {},
      jsCode:
          '''
        function createPlugin(host) {
          return {
            id: ${jsonEncode(id)},
            handleHttpRequest: (request) => request.endpoint === 'headerless'
              ? {
                  status: 200,
                  body: '<html><body>headerless</body></html>'
                }
              : {
                  status: 200,
                  headers: {'Content-Type': request.endpoint === 'data'
                    ? 'application/json'
                    : 'text/html; charset=utf-8'},
                  body: request.endpoint === 'data'
                    ? JSON.stringify({ok: true})
                    : '<html><body>page</body></html>'
                }
          };
        }
      ''',
    );
  }

  await load('surface.owner.reaplugin', hasSurfaces: true);
  await load('ordinary.other.reaplugin', hasSurfaces: false);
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
    final response = await _get(
      handler,
      id,
      'ui',
      'ui=1&surface=setup&embed=1',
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
    expect(policy, contains("worker-src 'none'"));
  });

  test('surface plugin keeps CSP after navigation drops embed', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final initial = await _get(handler, id, 'ui', 'ui=1&surface=setup&embed=1');
    expect(
      initial.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );

    final navigated = await _get(handler, id, 'next', 'ui=1');
    expect(
      navigated.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test('browser fallback for a declared surface keeps host CSP', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await _get(handler, id, 'ui', 'ui=1&surface=setup');
    expect(
      response.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test(
    'every executable document MIME type keeps host CSP for surfaces',
    () async {
      const id = 'surface.csp.reaplugin';
      final handler = await _handler(id);
      for (final endpoint in _executableEndpoints) {
        final response = await _get(handler, id, endpoint, 'ui=1');
        expect(
          response.headers['content-security-policy'],
          pluginSurfaceContentSecurityPolicy,
          reason: endpoint,
        );
      }
    },
  );

  test('executable document MIME detection covers XML and SVG variants', () {
    for (final type in [
      null,
      '',
      '   ',
      'text/html',
      'text/html; charset=utf-8',
      'application/xhtml+xml',
      'image/svg+xml; charset=utf-8',
      'application/xml',
      'text/xml',
      'application/foo+xml',
      'unknown/unknown',
      'unknown/unknown; charset=utf-8',
      'application/unknown',
      '*/*',
      'invalid',
      'invalid; charset=utf-8',
    ]) {
      expect(isExecutablePluginDocumentType(type), isTrue, reason: '$type');
    }
    for (final type in [
      'application/json',
      'text/css',
      'text/javascript',
      'application/wasm',
    ]) {
      expect(isExecutablePluginDocumentType(type), isFalse, reason: type);
    }
  });

  test(
    'malformed content types keep CSP after navigation drops embed',
    () async {
      const id = 'surface.csp.reaplugin';
      final handler = await _handler(id);
      for (final (endpoint, contentType) in [
        ('malformed', 'invalid'),
        ('malformedparam', 'invalid; charset=utf-8'),
      ]) {
        final response = await _get(handler, id, endpoint, 'ui=1');
        expect(response.headers['content-type'], contentType, reason: endpoint);
        expect(
          response.headers['content-security-policy'],
          pluginSurfaceContentSecurityPolicy,
          reason: endpoint,
        );
      }
    },
  );

  test('MIME-sniffed HTML keeps CSP after navigation drops embed', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    for (final (endpoint, contentType) in [
      ('unknown', 'unknown/unknown'),
      ('applicationunknown', 'application/unknown'),
      ('wildcard', '*/*'),
    ]) {
      final response = await _get(handler, id, endpoint, 'ui=1');
      expect(response.headers['content-type'], contentType, reason: endpoint);
      expect(
        response.headers['content-security-policy'],
        pluginSurfaceContentSecurityPolicy,
        reason: endpoint,
      );
    }
  });

  test('sheet marker treats MIME-sniffed HTML to a surface-less plugin as executable', () async {
    const id = 'ordinary.page.reaplugin';
    final handler = await _handler(id, hasSurfaces: false);
    for (final (endpoint, contentType) in [
      ('unknown', 'unknown/unknown'),
      ('applicationunknown', 'application/unknown'),
      ('wildcard', '*/*'),
      ('malformed', 'invalid'),
      ('malformedparam', 'invalid; charset=utf-8'),
    ]) {
      final response = await _get(
        handler,
        id,
        endpoint,
        'ui=1',
        headers: {
          'user-agent': 'Mozilla/5.0 $pluginSurfaceSheetUserAgentToken',
        },
      );
      expect(response.headers['content-type'], contentType, reason: endpoint);
      expect(
        response.headers['content-security-policy'],
        pluginSurfaceContentSecurityPolicy,
        reason: endpoint,
      );
    }
  });

  test(
    'headerless HTML keeps CSP after surface navigation drops embed',
    () async {
      const id = 'surface.csp.reaplugin';
      final handler = await _handler(id);
      final response = await _get(handler, id, 'headerless', 'ui=1');
      expect(response.statusCode, 200);
      expect(response.headers['content-type'], isNull);
      expect(
        response.headers['content-security-policy'],
        pluginSurfaceContentSecurityPolicy,
      );
    },
  );

  test('sheet marker treats headerless HTML to a surface-less plugin as executable', () async {
    final handler = await _twoPluginHandler();
    final response = await _get(
      handler,
      'ordinary.other.reaplugin',
      'headerless',
      'ui=1',
      headers: {'user-agent': 'Mozilla/5.0 $pluginSurfaceSheetUserAgentToken'},
    );
    expect(response.statusCode, 200);
    expect(response.headers['content-type'], isNull);
    expect(
      response.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test('a plugin policy is kept and intersected with host CSP', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await _get(handler, id, 'policy', 'ui=1');
    expect(
      response.headers['content-security-policy'],
      "script-src 'self', $pluginSurfaceContentSecurityPolicy",
    );
  });

  test(
    'permissive prefix before the host policy string is still intersected',
    () async {
      const id = 'surface.csp.reaplugin';
      final handler = await _handler(id);
      final response = await _get(handler, id, 'prefixpolicy', 'ui=1');
      expect(
        response.headers['content-security-policy'],
        'script-src *; $pluginSurfaceContentSecurityPolicy, '
        '$pluginSurfaceContentSecurityPolicy',
      );
    },
  );

  test('exact existing host policy is not duplicated', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await _get(handler, id, 'exactpolicy', 'ui=1');
    expect(
      response.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test('embedded non-document responses still get host CSP', () async {
    const id = 'surface.csp.reaplugin';
    final handler = await _handler(id);
    final response = await _get(handler, id, 'data', 'embed=1');
    expect(
      response.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
  });

  test(
    'surface plugin JSON responses keep their headers without embed',
    () async {
      const id = 'surface.csp.reaplugin';
      final handler = await _handler(id);
      final response = await _get(handler, id, 'data', 'ui=1');
      expect(response.headers['content-security-policy'], isNull);
    },
  );

  test(
    'ordinary pages of a plugin without surfaces keep their behavior',
    () async {
      const id = 'ordinary.page.reaplugin';
      final handler = await _handler(id, hasSurfaces: false);
      for (final query in ['', 'ui=1']) {
        final response = await _get(handler, id, 'ui', query);
        expect(response.statusCode, 200);
        expect(
          response.headers['content-security-policy'],
          isNull,
          reason: query,
        );
      }
    },
  );

  test(
    'plugin without surfaces still gets CSP when embedded in the sheet',
    () async {
      const id = 'ordinary.page.reaplugin';
      final handler = await _handler(id, hasSurfaces: false);
      final response = await _get(handler, id, 'ui', 'embed=1');
      expect(
        response.headers['content-security-policy'],
        pluginSurfaceContentSecurityPolicy,
      );
    },
  );

  test(
    'sheet navigation to a surface-less plugin keeps host CSP without embed',
    () async {
      final handler = await _twoPluginHandler();
      const sheetUa = 'Mozilla/5.0 $pluginSurfaceSheetUserAgentToken';
      final navigated = await _get(
        handler,
        'ordinary.other.reaplugin',
        'ui',
        'ui=1',
        headers: {'user-agent': sheetUa},
      );
      expect(navigated.statusCode, 200);
      expect(
        navigated.headers['content-security-policy'],
        pluginSurfaceContentSecurityPolicy,
      );

      final ordinaryBrowser = await _get(
        handler,
        'ordinary.other.reaplugin',
        'ui',
        'ui=1',
      );
      expect(ordinaryBrowser.statusCode, 200);
      expect(ordinaryBrowser.headers['content-security-policy'], isNull);
    },
  );

  test(
    'sheet iframe to a surface-less plugin keeps host CSP without embed',
    () async {
      final handler = await _twoPluginHandler();
      final iframe = await _get(
        handler,
        'ordinary.other.reaplugin',
        'xhtml',
        'ui=1',
        headers: {
          'user-agent': 'Mozilla/5.0 $pluginSurfaceSheetUserAgentToken',
          'referer': 'http://localhost:8080/api/v1/plugins/surface.owner.reaplugin/ui?embed=1',
          'sec-fetch-dest': 'iframe',
        },
      );
      expect(iframe.statusCode, 200);
      expect(
        iframe.headers['content-security-policy'],
        pluginSurfaceContentSecurityPolicy,
      );
    },
  );

  test('sheet marker covers executable documents on any API route', () async {
    final middleware = pluginSurfaceSheetCspMiddleware();
    final handler = middleware(
      (Request request) async =>
          Response.ok('<html></html>', headers: {'content-type': 'text/html'}),
    );
    final marked = await handler(
      Request(
        'GET',
        Uri.parse('http://localhost:8080/some-page'),
        headers: {
          'user-agent': 'Mozilla/5.0 $pluginSurfaceSheetUserAgentToken',
        },
      ),
    );
    expect(
      marked.headers['content-security-policy'],
      pluginSurfaceContentSecurityPolicy,
    );
    final ordinary = await handler(
      Request('GET', Uri.parse('http://localhost:8080/some-page')),
    );
    expect(ordinary.headers['content-security-policy'], isNull);
  });
}
