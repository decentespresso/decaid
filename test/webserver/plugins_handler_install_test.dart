import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../plugins/plugin_test_helpers.dart';

class _FailingSeedSourceService extends PluginSourceService {
  _FailingSeedSourceService(super.loader);

  @override
  void seedBundledSources() {
    throw StateError('source unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('plugin installation API', () {
    late Directory tempDir;
    late PluginLoaderService service;
    late Handler handler;

    const id = 'installed.reaplugin';
    const otherId = 'other.reaplugin';

    Map<String, dynamic> manifestJson({
      String pluginId = id,
      String version = '1.0.0',
      List<String> permissions = const [],
    }) => {
      'id': pluginId,
      'author': 'Test',
      'name': 'Test plugin',
      'description': 'Test plugin',
      'version': version,
      'apiVersion': 1,
      'permissions': permissions,
      'settings': <String, dynamic>{},
      'api': <Object>[],
    };

    String pluginJs(String pluginId) =>
        'function createPlugin() { return { id: "$pluginId", onLoad() {} }; }';

    List<int> pluginArchive({
      String pluginId = id,
      String version = '1.0.0',
      List<String> permissions = const [],
    }) {
      final archive = Archive()
        ..addFile(
          ArchiveFile.string(
            'repo-main/manifest.json',
            jsonEncode(
              manifestJson(
                pluginId: pluginId,
                version: version,
                permissions: permissions,
              ),
            ),
          ),
        )
        ..addFile(
          ArchiveFile.string('repo-main/plugin.js', pluginJs(pluginId)),
        );
      return ZipEncoder().encode(archive);
    }

    MockClient gitHubClient({
      String tag = 'v1.0.0',
      String commit = 'commit-1',
      List<int>? archive,
    }) {
      return MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('/releases/latest') ||
            url.contains('/releases/tags/')) {
          return http.Response(
            jsonEncode({
              'tag_name': tag,
              'assets': [
                {
                  'name': 'plugin.zip',
                  'browser_download_url': 'https://example.test/plugin.zip',
                },
              ],
            }),
            200,
          );
        }
        if (url.contains('/branches/')) {
          return http.Response(
            jsonEncode({
              'commit': {'sha': commit},
            }),
            200,
          );
        }
        return http.Response.bytes(archive ?? pluginArchive(), 200);
      });
    }

    Future<Response> post(String path, [Object? body]) async => handler(
      Request(
        'POST',
        Uri.parse('http://localhost$path'),
        body: body == null ? null : jsonEncode(body),
        headers: {'content-type': 'application/json'},
      ),
    );

    Future<Map<String, dynamic>> listedPlugin([String pluginId = id]) async {
      final res = await handler(
        Request('GET', Uri.parse('http://localhost/api/v1/plugins')),
      );
      final list = jsonDecode(await res.readAsString()) as List<dynamic>;
      return list.cast<Map<String, dynamic>>().firstWhere(
        (plugin) => plugin['id'] == pluginId,
      );
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('plugins_handler_install');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tempDir.path,
          );
      service = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      await service.initialize();
      for (final plugin in service.availablePlugins) {
        await service.removePlugin(plugin.id);
      }
      final app = Router().plus;
      PluginsHandler(
        pluginManager: service.pluginManager,
        pluginService: service,
      ).addRoutes(app);
      handler = app.call;
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await service.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('installs from a GitHub release and lists the source', () async {
      final res = await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'acme/plugin',
        }),
        gitHubClient,
      );

      expect(res.statusCode, 200);
      final body = jsonDecode(await res.readAsString());
      expect(body, containsPair('id', id));
      expect(body, containsPair('version', '1.0.0'));

      final listed = await listedPlugin();
      expect(listed['source']['kind'], 'github_release');
      expect(listed['source']['repo'], 'acme/plugin');
      expect(listed['source']['releaseTag'], 'v1.0.0');
      expect(listed['pendingUpdate'], isNull);
    });

    test('installs from a GitHub branch', () async {
      final res = await http.runWithClient(
        () => post('/api/v1/plugins/install/github-branch', {
          'repo': 'acme/plugin',
          'branch': 'dev',
        }),
        () => gitHubClient(commit: 'abcdef'),
      );

      expect(res.statusCode, 200);
      final listed = await listedPlugin();
      expect(listed['source']['kind'], 'github_branch');
      expect(listed['source']['branch'], 'dev');
      expect(listed['source']['commit'], 'abcdef');
    });

    test('a ref that is not a plain branch name returns 400 before GitHub '
        'is asked', () async {
      for (final branch in ['refs/pull/1/head', '../../../mallory/plugin']) {
        var requests = 0;
        final res = await http.runWithClient(
          () => post('/api/v1/plugins/install/github-branch', {
            'repo': 'acme/plugin',
            'branch': branch,
          }),
          () => MockClient((request) {
            requests++;
            return gitHubClient(commit: 'abcdef')
                .send(request)
                .then(http.Response.fromStream);
          }),
        );

        expect(res.statusCode, 400);
        expect(
          jsonDecode(await res.readAsString())['error'],
          contains('Invalid branch name'),
        );
        expect(requests, 0);
        expect(service.getPluginManifest(id), isNull);
      }
    });

    test('rejects a missing repo with 400', () async {
      final res = await post('/api/v1/plugins/install/github-release', {});
      expect(res.statusCode, 400);
    });

    test('malformed release data returns a safe validation error', () async {
      final response = await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'acme/plugin',
        }),
        () => MockClient(
          (_) async =>
              http.Response('{ broken https://private.example/internal', 200),
        ),
      );
      expect(response.statusCode, 400);
      expect(
        jsonDecode(await response.readAsString())['error'],
        "Couldn't install the plugin. The downloaded data or package is invalid. Check the source and try again.",
      );
    });

    for (final (name, endpoint, payload) in <(String, String, Object?)>[
      ('missing release fields', 'github-release', {}),
      ('wrong release shape', 'github-release', ['https://private.example']),
      (
        'invalid release asset',
        'github-release',
        {
          'tag_name': 'v1.0.0',
          'assets': [
            {'name': 'private-example.zip'},
          ],
        },
      ),
      ('wrong commit shape', 'github-branch', ['https://private.example']),
      (
        'invalid commit field',
        'github-branch',
        {
          'commit': {'sha': 123},
        },
      ),
    ]) {
      test('$name returns HTTP 400 without response diagnostics', () async {
        final response = await http.runWithClient(
          () => post('/api/v1/plugins/install/$endpoint', {
            'repo': 'acme/plugin',
          }),
          () =>
              MockClient((_) async => http.Response(jsonEncode(payload), 200)),
        );
        expect(response.statusCode, 400);
        final error =
            jsonDecode(await response.readAsString())['error'] as String;
        expect(error, startsWith("Couldn't install the plugin. GitHub"));
        expect(error, isNot(contains('private')));
        expect(service.getPluginManifest(id), isNull);
      });
    }

    test(
      'offline installation and update checks report friendly errors',
      () async {
        MockClient offline() => MockClient(
          (_) async => throw const SocketException('private host lookup'),
        );
        final install = await http.runWithClient(
          () => post('/api/v1/plugins/install/github-release', {
            'repo': 'acme/plugin',
          }),
          offline,
        );
        expect(install.statusCode, 500);
        expect(
          jsonDecode(await install.readAsString())['error'],
          "Couldn't install the plugin. Check your internet connection and try again.",
        );
        await http.runWithClient(
          () => post('/api/v1/plugins/install/github-release', {
            'repo': 'acme/plugin',
          }),
          gitHubClient,
        );
        final update = await http.runWithClient(
          () => post('/api/v1/plugins/update'),
          offline,
        );
        expect(update.statusCode, 200);
        final updateBody = jsonDecode(await update.readAsString());
        final results = (updateBody['results'] as List)
            .cast<Map<String, dynamic>>();
        final failed = results.firstWhere(
          (result) => result['item'] == id && result['status'] == 'failed',
        );
        expect(failed['error'], contains('Check your internet connection'));
        expect(failed['error'], isNot(contains('SocketException')));
        final listed = await listedPlugin();
        expect(
          listed['source']['lastError'],
          isNot(contains('SocketException')),
        );
      },
    );

    test('rejects a tag that disagrees with the manifest with 400', () async {
      final res = await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'acme/plugin',
        }),
        () => gitHubClient(tag: 'v9.9.9'),
      );

      expect(res.statusCode, 400);
      expect(await res.readAsString(), contains('does not match'));
    });

    test(
      'the URL installer stays unimplemented and points elsewhere',
      () async {
        final res = await post('/api/v1/plugins/install', {
          'url': 'https://example.test/plugin.zip',
        });

        expect(res.statusCode, 501);
        expect(await res.readAsString(), contains('github-release'));
      },
    );

    test('update-all reports success', () async {
      await http.runWithClient(
        () => post('/api/v1/plugins/install/github-branch', {
          'repo': 'acme/plugin',
        }),
        () => gitHubClient(commit: 'first'),
      );

      final res = await http.runWithClient(
        () => post('/api/v1/plugins/update'),
        () => gitHubClient(commit: 'second'),
      );

      expect(res.statusCode, 200);
      final listed = await listedPlugin();
      expect(listed['source']['commit'], 'second');
    });

    test(
      'a permission-escalating update waits for a credentialed approval',
      () async {
        await http.runWithClient(
          () => post('/api/v1/plugins/install/github-release', {
            'repo': 'acme/plugin',
          }),
          () => gitHubClient(archive: pluginArchive(permissions: ['log'])),
        );

        await http.runWithClient(
          () => post('/api/v1/plugins/update'),
          () => gitHubClient(
            tag: 'v1.1.0',
            archive: pluginArchive(
              version: '1.1.0',
              permissions: ['log', 'proxy.decent_api'],
            ),
          ),
        );

        final listed = await listedPlugin();
        expect(listed['version'], '1.0.0');
        expect(listed['pendingUpdate']['version'], '1.1.0');
        expect(listed['pendingUpdate']['addedPermissions'], [
          'proxy.decent_api',
        ]);

        final approved = await http.runWithClient(
          () => post('/api/v1/plugins/$id/update/approve'),
          () => gitHubClient(
            tag: 'v1.1.0',
            archive: pluginArchive(
              version: '1.1.0',
              permissions: ['log', 'proxy.decent_api'],
            ),
          ),
        );

        expect(approved.statusCode, 403);
        final after = await listedPlugin();
        expect(after['version'], '1.0.0');
        expect(after['pendingUpdate']['version'], '1.1.0');
      },
    );

    test('approving without a pending update is a conflict', () async {
      await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'acme/plugin',
        }),
        gitHubClient,
      );

      final res = await post('/api/v1/plugins/$id/update/approve');
      expect(res.statusCode, 409);
    });

    test('approving an unknown plugin is a 404', () async {
      final res = await post('/api/v1/plugins/nope.reaplugin/update/approve');
      expect(res.statusCode, 404);
    });

    test('update reports an updated and a failed item together', () async {
      await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'acme/plugin',
        }),
        gitHubClient,
      );
      await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'other/plugin',
        }),
        () => gitHubClient(archive: pluginArchive(pluginId: otherId)),
      );

      final res = await http.runWithClient(
        () => post('/api/v1/plugins/update'),
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('/repos/acme/plugin/')) {
            if (url.contains('/releases/latest')) {
              return http.Response(
                jsonEncode({
                  'tag_name': 'v1.1.0',
                  'assets': [
                    {
                      'name': 'plugin.zip',
                      'browser_download_url':
                          'https://example.test/acme-plugin.zip',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response.bytes(pluginArchive(version: '1.1.0'), 200);
          }
          if (url.contains('/repos/other/plugin/')) {
            return http.Response('boom', 500);
          }
          if (url.endsWith('/acme-plugin.zip')) {
            return http.Response.bytes(pluginArchive(version: '1.1.0'), 200);
          }
          return http.Response('not found: $url', 404);
        }),
      );

      expect(res.statusCode, 200);
      final body = jsonDecode(await res.readAsString());
      final results = (body['results'] as List).cast<Map<String, dynamic>>();
      expect(results, hasLength(2));

      final updated = results.firstWhere((result) => result['item'] == id);
      expect(updated['status'], 'updated');

      final failed = results.firstWhere((result) => result['item'] == otherId);
      expect(failed['status'], 'failed');
      expect(failed['error'], contains('could not complete'));
      expect(failed['error'], isNot(contains('example.test')));

      expect((await listedPlugin())['version'], '1.1.0');
    });

    test(
      'update preserves pendingApproval without activating new permissions',
      () async {
        await http.runWithClient(
          () => post('/api/v1/plugins/install/github-release', {
            'repo': 'acme/plugin',
          }),
          () => gitHubClient(archive: pluginArchive(permissions: ['log'])),
        );

        final res = await http.runWithClient(
          () => post('/api/v1/plugins/update'),
          () => gitHubClient(
            tag: 'v1.1.0',
            archive: pluginArchive(
              version: '1.1.0',
              permissions: ['log', 'proxy.decent_api'],
            ),
          ),
        );

        expect(res.statusCode, 200);
        final body = jsonDecode(await res.readAsString());
        final results = (body['results'] as List).cast<Map<String, dynamic>>();
        expect(results.single['status'], 'pendingApproval');
        expect(results.single['item'], id);

        final listed = await listedPlugin();
        expect(listed['version'], '1.0.0');
        expect(listed['pendingUpdate']['version'], '1.1.0');
        expect(listed['pendingUpdate']['addedPermissions'], [
          'proxy.decent_api',
        ]);
        expect(listed['permissions'], ['log']);
      },
    );

    test('all-failed update returns 200 with a friendly error', () async {
      await http.runWithClient(
        () => post('/api/v1/plugins/install/github-release', {
          'repo': 'acme/plugin',
        }),
        gitHubClient,
      );

      final res = await http.runWithClient(
        () => post('/api/v1/plugins/update'),
        () => MockClient((_) async => http.Response('boom', 500)),
      );

      expect(res.statusCode, 200);
      final body = jsonDecode(await res.readAsString());
      final results = (body['results'] as List).cast<Map<String, dynamic>>();
      expect(results, hasLength(1));
      expect(results.single['status'], 'failed');
      expect(results.single['item'], id);
      expect(
        results.single['error'],
        'The service could not complete the request. Try again later.',
      );

      final listed = await listedPlugin();
      expect(listed['source']['lastError'], contains('could not complete'));
      expect(listed['source']['lastError'], isNot(contains('boom')));
    });

    test('a check-machinery failure returns 500', () async {
      final failing = _FailingSeedSourceService(service);
      final app = Router().plus;
      PluginsHandler(
        pluginManager: service.pluginManager,
        pluginService: service,
        pluginSourceService: failing,
      ).addRoutes(app);

      final res = await app.call(
        Request('POST', Uri.parse('http://localhost/api/v1/plugins/update')),
      );

      expect(res.statusCode, 500);
      expect(await res.readAsString(), contains('error'));
    });
  });
}
