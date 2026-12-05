import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/util/remote_update_exception.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

class _FailingSeedSourceService extends PluginSourceService {
  _FailingSeedSourceService(super.loader);

  bool fail = true;

  @override
  void seedBundledSources() {
    if (fail) throw StateError('source unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PluginSourceService', () {
    late Directory tempDir;
    late PluginLoaderService loader;
    late PluginSourceService service;

    const id = 'managed.reaplugin';

    Map<String, dynamic> manifestJson(
      String pluginId, {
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

    String pluginJs(String pluginId, {String marker = ''}) =>
        '''
// $marker
function createPlugin() {
  return { id: "$pluginId", onLoad() {} };
}
''';

    List<int> makeArchive(
      Map<String, String> files, {
      String prefix = 'repo-main/',
    }) {
      final archive = Archive();
      files.forEach((path, content) {
        archive.addFile(ArchiveFile.string('$prefix$path', content));
      });
      return ZipEncoder().encode(archive);
    }

    List<int> pluginArchive({
      String pluginId = id,
      String version = '1.0.0',
      List<String> permissions = const [],
      String marker = '',
      String prefix = 'repo-main/',
    }) => makeArchive({
      'manifest.json': jsonEncode(
        manifestJson(pluginId, version: version, permissions: permissions),
      ),
      'plugin.js': pluginJs(pluginId, marker: marker),
    }, prefix: prefix);

    String releaseJson(String tag, List<String> assetNames) => jsonEncode({
      'tag_name': tag,
      'name': tag,
      'assets': [
        for (final name in assetNames)
          {
            'name': name,
            'browser_download_url': 'https://example.test/assets/$name',
          },
      ],
    });

    MockClient gitHubClient({
      String tag = 'v1.0.0',
      List<String> assets = const ['plugin.zip'],
      List<int>? releaseArchive,
      String commit = 'commit-1',
      List<int>? branchArchive,
    }) {
      return MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('/releases/latest') || url.endsWith('/releases')) {
          final body = releaseJson(tag, assets);
          return http.Response(
            url.endsWith('/releases') ? '[$body]' : body,
            200,
          );
        }
        if (url.contains('/releases/tags/')) {
          return http.Response(releaseJson(url.split('/').last, assets), 200);
        }
        if (url.contains('/branches/')) {
          return http.Response(
            jsonEncode({
              'commit': {'sha': commit},
            }),
            200,
          );
        }
        if (url.startsWith('https://example.test/assets/')) {
          return http.Response.bytes(releaseArchive ?? pluginArchive(), 200);
        }
        if (url.contains('/archive/')) {
          return http.Response.bytes(branchArchive ?? pluginArchive(), 200);
        }
        return http.Response('not found: $url', 404);
      });
    }

    File sourceFile(String pluginId) =>
        File('${tempDir.path}/plugins/$pluginId/.rea_source.json');

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('plugin_source_service');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tempDir.path,
          );
      loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      await loader.initialize();
      for (final plugin in loader.availablePlugins) {
        await loader.removePlugin(plugin.id);
      }
      service = PluginSourceService(loader);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await loader.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'concurrent plugin checks share one future and allow another check',
      () async {
        await http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          gitHubClient,
        );
        final release = Completer<http.Response>();
        var releaseRequests = 0;
        await http.runWithClient(
          () async {
            final first = service.checkForPluginUpdates();
            final second = service.checkForPluginUpdates();
            try {
              expect(second, same(first));
              expect(service.updateCheck.value, isNotNull);
            } finally {
              release.complete(http.Response(releaseJson('v1.0.0', []), 200));
              await Future.wait([first, second]);
            }
            expect(releaseRequests, 1);
            expect(service.updateCheck.value, isNull);
            await service.checkForPluginUpdates();
            expect(releaseRequests, 2);
          },
          () => MockClient((request) async {
            if (!request.url.path.contains('/acme/plugin/')) {
              return http.Response('', 404);
            }
            releaseRequests++;
            return release.future;
          }),
        );
      },
    );

    test('updateAllPlugins joins an in-flight report check', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );
      final release = Completer<http.Response>();
      var releaseRequests = 0;
      await http.runWithClient(
        () async {
          final report = service.checkForPluginUpdates();
          final legacy = service.updateAllPlugins();
          release.complete(http.Response(releaseJson('v1.0.0', []), 200));
          await Future.wait([report, legacy]);
          expect(releaseRequests, 1);
        },
        () => MockClient((request) async {
          if (!request.url.path.contains('/acme/plugin/')) {
            return http.Response('', 404);
          }
          releaseRequests++;
          return release.future;
        }),
      );
    });

    test(
      'failed plugin checks clear the shared future and allow retry',
      () async {
        final failing = _FailingSeedSourceService(loader);
        final first = failing.updateAllPlugins();
        expect(failing.updateCheck.value, isNotNull);
        await expectLater(first, throwsStateError);
        expect(failing.updateCheck.value, isNull);
        failing.fail = false;
        await failing.updateAllPlugins();
        expect(failing.updateCheck.value, isNull);
      },
    );

    test('malformed update manifests persist only safe guidance', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );
      final archive = makeArchive({
        'manifest.json': '{ broken https://private.example/internal',
        'plugin.js': pluginJs(id),
      });
      await expectLater(
        http.runWithClient(
          service.updateAllPlugins,
          () => gitHubClient(tag: 'v2.0.0', releaseArchive: archive),
        ),
        throwsA(isA<RemoteUpdateException>()),
      );
      expect(
        service.sourceFor(id)!.lastError,
        "Couldn't update the plugin. The plugin manifest is invalid. Check the package and try again.",
      );
      expect(loader.getPluginManifest(id)!.version, '1.0.0');
    });

    test('release ZIP downloads send the versioned user agent', () async {
      final seen = <http.Request>[];
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => MockClient((request) async {
          seen.add(request);
          final url = request.url.toString();
          if (url.contains('/releases/latest')) {
            return http.Response(releaseJson('v1.0.0', ['plugin.zip']), 200);
          }
          if (url.startsWith('https://example.test/assets/')) {
            return http.Response.bytes(pluginArchive(), 200);
          }
          return http.Response('not found: $url', 404);
        }),
      );

      final asset = seen.singleWhere(
        (request) =>
            request.url.toString() == 'https://example.test/assets/plugin.zip',
      );
      expect(asset.headers['user-agent'], 'Decaid/${BuildInfo.version}');
      expect(asset.followRedirects, isFalse);
      expect(asset.headers.containsKey('authorization'), isFalse);
      expect(
        seen.map((request) => request.headers['user-agent']),
        everyElement('Decaid/${BuildInfo.version}'),
      );
    });

    test('installs from a GitHub release and records provenance', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.githubRelease);
      expect(source.repo, 'acme/plugin');
      expect(source.releaseTag, 'v1.0.0');
      expect(source.installedAt, isNotNull);
      expect(source.lastChecked, isNotNull);
    });

    test('rejects a release tag that is not X.Y.Z or vX.Y.Z', () async {
      await expectLater(
        http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          () => gitHubClient(tag: 'release-2026'),
        ),
        throwsA(
          isA<PluginPackageException>().having(
            (e) => e.message,
            'message',
            contains('X.Y.Z'),
          ),
        ),
      );
      expect(loader.getPluginManifest(id), isNull);
    });

    test('rejects a release tag that disagrees with the manifest', () async {
      await expectLater(
        http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          () => gitHubClient(tag: 'v2.0.0'),
        ),
        throwsA(
          isA<PluginPackageException>().having(
            (e) => e.message,
            'message',
            contains('does not match manifest version'),
          ),
        ),
      );
    });

    test('accepts a tag without the v prefix', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(tag: '1.0.0'),
      );

      expect(service.sourceFor(id)?.releaseTag, '1.0.0');
    });

    test(
      'requires an explicit asset when a release has several zips',
      () async {
        await expectLater(
          http.runWithClient(
            () => service.installFromGitHubRelease('acme/plugin'),
            () => gitHubClient(assets: ['one.zip', 'two.zip']),
          ),
          throwsA(
            isA<PluginPackageException>().having(
              (e) => e.message,
              'message',
              contains('name the one to install'),
            ),
          ),
        );

        await http.runWithClient(
          () => service.installFromGitHubRelease(
            'acme/plugin',
            assetName: 'two.zip',
          ),
          () => gitHubClient(assets: ['one.zip', 'two.zip']),
        );
        expect(service.sourceFor(id)?.assetName, 'two.zip');
      },
    );

    test('installs from a GitHub branch and records the commit', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin', branch: 'dev'),
        () => gitHubClient(commit: 'abc123'),
      );

      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.githubBranch);
      expect(source.branch, 'dev');
      expect(source.commit, 'abc123');
    });

    test('branch update follows the commit, not the version', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(commit: 'first'),
      );

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          commit: 'second',
          branchArchive: pluginArchive(marker: 'v2 content'),
        ),
      );

      expect(service.sourceFor(id)?.commit, 'second');
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(
        File('${tempDir.path}/plugins/$id/plugin.js').readAsStringSync(),
        contains('v2 content'),
      );
    });

    test('a branch install downloads the commit it records', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('/branches/')) {
            return http.Response(
              jsonEncode({
                'commit': {'sha': 'commit-1'},
              }),
              200,
            );
          }
          if (url.endsWith('/archive/commit-1.zip')) {
            return http.Response.bytes(pluginArchive(version: '1.0.0'), 200);
          }
          if (url.contains('/archive/refs/heads/')) {
            return http.Response.bytes(pluginArchive(version: '2.0.0'), 200);
          }
          return http.Response('not found: $url', 404);
        }),
      );

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(service.sourceFor(id)!.commit, 'commit-1');
    });

    test('a branch update downloads the commit it records', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(commit: 'commit-1'),
      );

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('/branches/')) {
            return http.Response(
              jsonEncode({
                'commit': {'sha': 'commit-2'},
              }),
              200,
            );
          }
          if (url.endsWith('/archive/commit-2.zip')) {
            return http.Response.bytes(pluginArchive(version: '1.1.0'), 200);
          }
          if (url.contains('/archive/refs/heads/')) {
            return http.Response.bytes(pluginArchive(version: '1.2.0'), 200);
          }
          return http.Response('not found: $url', 404);
        }),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(service.sourceFor(id)!.commit, 'commit-2');
    });

    test('an unchanged commit only moves lastChecked', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(commit: 'same'),
      );
      final before = service.sourceFor(id)!.lastChecked!;

      await Future.delayed(const Duration(milliseconds: 5));
      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(commit: 'same'),
      );

      final after = service.sourceFor(id)!;
      expect(after.commit, 'same');
      expect(after.lastChecked!.isAfter(before), isTrue);
    });

    test('a release update with reduced permissions installs', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(
          releaseArchive: pluginArchive(permissions: ['log', 'api']),
        ),
      );

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(version: '1.1.0', permissions: ['log']),
        ),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(service.sourceFor(id)?.pendingUpdate, isNull);
    });

    test('an added permission blocks the automatic update', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(releaseArchive: pluginArchive(permissions: ['log'])),
      );

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(
            version: '1.1.0',
            permissions: ['log', 'proxy.decent_api'],
          ),
        ),
      );

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      final pending = service.sourceFor(id)!.pendingUpdate!;
      expect(pending.version, '1.1.0');
      expect(pending.releaseTag, 'v1.1.0');
      expect(pending.addedPermissions, ['proxy.decent_api']);
    });

    test('an added branch permission blocks the automatic update', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(
          commit: 'first',
          branchArchive: pluginArchive(permissions: ['log']),
        ),
      );

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          commit: 'second',
          branchArchive: pluginArchive(
            version: '1.1.0',
            permissions: ['log', 'proxy.decent_api'],
          ),
        ),
      );

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      final source = service.sourceFor(id)!;
      expect(source.commit, 'first');
      final pending = source.pendingUpdate!;
      expect(pending.version, '1.1.0');
      expect(pending.commit, 'second');
      expect(pending.addedPermissions, ['proxy.decent_api']);
    });

    test('approving a pending update installs it', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(releaseArchive: pluginArchive(permissions: ['log'])),
      );
      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(
            version: '1.1.0',
            permissions: ['log', 'proxy.decent_api'],
          ),
        ),
      );

      await http.runWithClient(
        () => service.approvePendingUpdate(id),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(
            version: '1.1.0',
            permissions: ['log', 'proxy.decent_api'],
          ),
        ),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(service.sourceFor(id)?.pendingUpdate, isNull);
    });

    test('approval installs the reviewed release, not a newer one', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(releaseArchive: pluginArchive(permissions: ['log'])),
      );
      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          assets: ['plugin-1.1.0.zip'],
          releaseArchive: pluginArchive(
            version: '1.1.0',
            permissions: ['log', 'proxy.decent_api'],
          ),
        ),
      );
      expect(service.sourceFor(id)!.pendingUpdate!.releaseTag, 'v1.1.0');

      await http.runWithClient(
        () => service.approvePendingUpdate(id),
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('/releases/latest')) {
            return http.Response(
              releaseJson('v1.2.0', ['plugin-1.2.0.zip']),
              200,
            );
          }
          if (url.endsWith('/releases/tags/v1.1.0')) {
            return http.Response(
              releaseJson('v1.1.0', ['plugin-1.1.0.zip']),
              200,
            );
          }
          if (url.endsWith('plugin-1.1.0.zip')) {
            return http.Response.bytes(
              pluginArchive(
                version: '1.1.0',
                permissions: ['log', 'proxy.decent_api'],
              ),
              200,
            );
          }
          if (url.endsWith('plugin-1.2.0.zip')) {
            return http.Response.bytes(
              pluginArchive(
                version: '1.2.0',
                permissions: [
                  'log',
                  'proxy.decent_api',
                  'proxy.decent_api.write',
                ],
              ),
              200,
            );
          }
          return http.Response('not found: $url', 404);
        }),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(service.sourceFor(id)!.releaseTag, 'v1.1.0');
      expect(service.sourceFor(id)!.pendingUpdate, isNull);
    });

    test('a release re-cut at the approved tag needs a new approval', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(releaseArchive: pluginArchive(permissions: ['log'])),
      );
      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(
            version: '1.1.0',
            permissions: ['log', 'proxy.decent_api'],
          ),
        ),
      );

      await expectLater(
        http.runWithClient(
          () => service.approvePendingUpdate(id),
          () => gitHubClient(
            tag: 'v1.1.0',
            releaseArchive: pluginArchive(
              version: '1.1.0',
              permissions: [
                'log',
                'proxy.decent_api',
                'proxy.decent_api.write',
              ],
            ),
          ),
        ),
        throwsA(isA<PluginApprovalRequiredException>()),
      );

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(service.sourceFor(id)!.pendingUpdate!.addedPermissions, [
        'proxy.decent_api',
        'proxy.decent_api.write',
      ]);
    });

    test('approval installs the reviewed commit, not the new head', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(commit: 'commit-1'),
      );
      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          commit: 'commit-2',
          branchArchive: pluginArchive(version: '1.1.0', permissions: ['log']),
        ),
      );
      expect(service.sourceFor(id)!.pendingUpdate!.commit, 'commit-2');

      await http.runWithClient(
        () => service.approvePendingUpdate(id),
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('/branches/')) {
            return http.Response(
              jsonEncode({
                'commit': {'sha': 'commit-3'},
              }),
              200,
            );
          }
          if (url.endsWith('/archive/commit-2.zip')) {
            return http.Response.bytes(
              pluginArchive(version: '1.1.0', permissions: ['log']),
              200,
            );
          }
          if (url.contains('/archive/refs/heads/')) {
            return http.Response.bytes(
              pluginArchive(version: '2.0.0', permissions: ['log', 'emit']),
              200,
            );
          }
          return http.Response('not found: $url', 404);
        }),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      final source = service.sourceFor(id)!;
      expect(source.commit, 'commit-2');
      expect(source.pendingUpdate, isNull);
    });

    test('a branch commit that lowers the version is refused', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(
          commit: 'commit-1',
          branchArchive: pluginArchive(version: '2.0.0'),
        ),
      );

      await expectLater(
        http.runWithClient(
          () => service.updateAllPlugins(),
          () => gitHubClient(
            commit: 'commit-2',
            branchArchive: pluginArchive(version: '1.0.0'),
          ),
        ),
        throwsA(isA<RemoteUpdateException>()),
      );

      expect(loader.getPluginManifest(id)?.version, '2.0.0');
      final source = service.sourceFor(id)!;
      expect(source.commit, 'commit-1');
      expect(source.lastError, isNotNull);
    });

    test('approving without a pending update is an error', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );

      await expectLater(
        service.approvePendingUpdate(id),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
    });

    test('a running plugin is restarted on the new version', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );
      await loader.enablePlugin(id);

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(version: '1.1.0'),
        ),
      );

      expect(loader.isPluginLoaded(id), isTrue);
      expect(await loader.shouldAutoLoad(id), isTrue);
      expect(loader.getPluginManifest(id)?.version, '1.1.0');
    });

    test('a disabled plugin stays unloaded across an update', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: pluginArchive(version: '1.1.0'),
        ),
      );

      expect(loader.isPluginLoaded(id), isFalse);
      expect(await loader.shouldAutoLoad(id), isFalse);
    });

    test('settings survive an update', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        () => gitHubClient(
          releaseArchive: makeArchive({
            'manifest.json': jsonEncode({
              ...manifestJson(id),
              'settings': {
                'Token': {'type': 'string'},
              },
            }),
            'plugin.js': pluginJs(id),
          }),
        ),
      );
      await loader.savePluginSettings(id, {'Token': 'abc'});

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => gitHubClient(
          tag: 'v1.1.0',
          releaseArchive: makeArchive({
            'manifest.json': jsonEncode({
              ...manifestJson(id, version: '1.1.0'),
              'settings': {
                'Token': {'type': 'string'},
              },
            }),
            'plugin.js': pluginJs(id),
          }),
        ),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(await loader.pluginSettings(id), containsPair('Token', 'abc'));
    });

    test('one plugin failing does not stop the others', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('broken/plugin'),
        () => gitHubClient(commit: 'first'),
      );
      await http.runWithClient(
        () => service.installFromGitHubBranch('good/plugin'),
        () => gitHubClient(
          commit: 'first',
          branchArchive: pluginArchive(pluginId: 'other.reaplugin'),
        ),
      );

      await expectLater(
        http.runWithClient(() => service.updateAllPlugins(), () {
          return MockClient((request) async {
            final url = request.url.toString();
            if (url.contains('broken/plugin')) {
              return http.Response('boom', 500);
            }
            if (url.contains('/branches/')) {
              return http.Response(
                jsonEncode({
                  'commit': {'sha': 'second'},
                }),
                200,
              );
            }
            return http.Response.bytes(
              pluginArchive(pluginId: 'other.reaplugin', marker: 'fresh'),
              200,
            );
          });
        }),
        throwsA(
          isA<RemoteUpdateException>()
              .having((error) => error.attemptedCount, 'attemptedCount', 2)
              .having((error) => error.failures.length, 'failures', 1),
        ),
      );

      expect(service.sourceFor(id)!.lastError, isNotNull);
      expect(service.sourceFor(id)!.commit, 'first');
      expect(service.sourceFor('other.reaplugin')!.commit, 'second');
      expect(service.sourceFor('other.reaplugin')!.lastError, isNull);
    });

    test(
      'checkForPluginUpdates reports per-item statuses without throwing',
      () async {
        await http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          gitHubClient,
        );

        final current = await http.runWithClient(
          () => service.checkForPluginUpdates(),
          () => gitHubClient(tag: 'v1.0.0'),
        );
        expect(current.hasFailures, isFalse);
        expect(current.results.single.item, id);
        expect(
          current.results.single.status,
          RemoteUpdateStatus.alreadyCurrent,
        );

        final updated = await http.runWithClient(
          () => service.checkForPluginUpdates(),
          () => gitHubClient(
            tag: 'v1.1.0',
            releaseArchive: pluginArchive(version: '1.1.0'),
          ),
        );
        expect(updated.hasFailures, isFalse);
        expect(updated.results.single.status, RemoteUpdateStatus.updated);
        expect(loader.getPluginManifest(id)?.version, '1.1.0');
      },
    );

    test(
      'checkForPluginUpdates records pendingApproval for new permissions',
      () async {
        await http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          () =>
              gitHubClient(releaseArchive: pluginArchive(permissions: ['log'])),
        );

        final report = await http.runWithClient(
          () => service.checkForPluginUpdates(),
          () => gitHubClient(
            tag: 'v1.1.0',
            releaseArchive: pluginArchive(
              version: '1.1.0',
              permissions: ['log', 'proxy.decent_api'],
            ),
          ),
        );
        expect(report.hasFailures, isFalse);
        expect(
          report.results.single.status,
          RemoteUpdateStatus.pendingApproval,
        );
        expect(loader.getPluginManifest(id)?.version, '1.0.0');
        expect(service.sourceFor(id)?.pendingUpdate?.version, '1.1.0');
      },
    );

    test(
      'checkForPluginUpdates keeps per-item failures and does not throw',
      () async {
        await http.runWithClient(
          () => service.installFromGitHubBranch('broken/plugin'),
          () => gitHubClient(commit: 'first'),
        );
        await http.runWithClient(
          () => service.installFromGitHubBranch('good/plugin'),
          () => gitHubClient(
            commit: 'first',
            branchArchive: pluginArchive(pluginId: 'other.reaplugin'),
          ),
        );

        final report = await http.runWithClient(
          () => service.checkForPluginUpdates(),
          () => MockClient((request) async {
            final url = request.url.toString();
            if (url.contains('broken/plugin')) {
              return http.Response('boom', 500);
            }
            if (url.contains('/branches/')) {
              return http.Response(
                jsonEncode({
                  'commit': {'sha': 'second'},
                }),
                200,
              );
            }
            return http.Response.bytes(
              pluginArchive(pluginId: 'other.reaplugin', marker: 'fresh'),
              200,
            );
          }),
        );

        expect(report.hasFailures, isTrue);
        expect(report.results, hasLength(2));
        expect(report.results.map((r) => r.status).toSet(), {
          RemoteUpdateStatus.failed,
          RemoteUpdateStatus.updated,
        });
        expect(report.failures.single.item, id);
        expect(service.sourceFor(id)?.lastError, isNotNull);
        expect(service.sourceFor(id)?.commit, 'first');
        expect(service.sourceFor('other.reaplugin')?.commit, 'second');
      },
    );

    test(
      'diagnostic metadata failure does not stop the remaining updates',
      () async {
        await http.runWithClient(
          () => service.installFromGitHubBranch('broken/plugin'),
          () => gitHubClient(commit: 'first'),
        );
        await http.runWithClient(
          () => service.installFromGitHubBranch('good/plugin'),
          () => gitHubClient(
            commit: 'first',
            branchArchive: pluginArchive(pluginId: 'other.reaplugin'),
          ),
        );

        await expectLater(
          http.runWithClient(
            () => service.updateAllPlugins(),
            () => MockClient((request) async {
              if (request.url.toString().contains('broken/plugin')) {
                final metadata = sourceFile(id);
                metadata.deleteSync();
                Directory(metadata.path).createSync();
                return http.Response('private upstream diagnostics', 500);
              }
              if (request.url.path.contains('/branches/')) {
                return http.Response(
                  jsonEncode({
                    'commit': {'sha': 'second'},
                  }),
                  200,
                );
              }
              return http.Response.bytes(
                pluginArchive(pluginId: 'other.reaplugin'),
                200,
              );
            }),
          ),
          throwsA(
            isA<RemoteUpdateException>()
                .having((error) => error.attemptedCount, 'attemptedCount', 2)
                .having(
                  (error) => error.failures.map((failure) => failure.item),
                  'failed items',
                  [id],
                ),
          ),
        );

        expect(service.sourceFor('other.reaplugin')!.commit, 'second');
        expect(service.sourceFor('other.reaplugin')!.lastError, isNull);
        expect(service.updateCheck.value, isNull);
      },
    );

    test('a local zip install is a snapshot that never auto-updates', () async {
      final zip = File('${tempDir.path}/plugin.zip')
        ..writeAsBytesSync(pluginArchive(prefix: 'wrapper/'));

      await service.installFromZip(zip.path);

      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.localZip);
      expect(source.kind.isManaged, isFalse);

      await http.runWithClient(
        () => service.updateAllPlugins(),
        () => MockClient(
          (_) async => throw StateError('managed update must not run'),
        ),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
    });

    test('a flat local zip installs too', () async {
      final zip = File('${tempDir.path}/flat.zip')
        ..writeAsBytesSync(pluginArchive(prefix: ''));

      await service.installFromZip(zip.path);

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
    });

    test('removing a plugin clears its source metadata', () async {
      await http.runWithClient(
        () => service.installFromGitHubRelease('acme/plugin'),
        gitHubClient,
      );
      expect(sourceFile(id).existsSync(), isTrue);

      await loader.removePlugin(id);

      expect(sourceFile(id).existsSync(), isFalse);
      expect(loader.getPluginManifest(id), isNull);
    });

    test('an update carrying a different plugin is rejected', () async {
      await http.runWithClient(
        () => service.installFromGitHubBranch('acme/plugin'),
        () => gitHubClient(commit: 'first'),
      );

      await expectLater(
        http.runWithClient(
          () => service.updateAllPlugins(),
          () => gitHubClient(
            commit: 'second',
            branchArchive: pluginArchive(pluginId: 'someone-else.reaplugin'),
          ),
        ),
        throwsA(isA<RemoteUpdateException>()),
      );

      expect(loader.getPluginManifest('someone-else.reaplugin'), isNull);
      final source = service.sourceFor(id)!;
      expect(source.commit, 'first');
      expect(source.lastError, contains('someone-else.reaplugin'));
    });
  });
}
