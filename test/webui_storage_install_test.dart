import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import 'helpers/mock_settings_service.dart';

class _UserSkinStorage extends WebUIStorage {
  _UserSkinStorage(super.settingsController);

  @override
  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() async =>
      const [];
}

class _BlockedUpdateStorage extends WebUIStorage {
  _BlockedUpdateStorage(super.settingsController);

  final completion = Completer<void>();
  int downloadCalls = 0;

  @override
  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() async {
    downloadCalls++;
    await completion.future;
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebUIStorage install overwrite semantics', () {
    late Directory tmpRoot;
    late Directory webUIDir;
    late WebUIStorage storage;

    setUp(() async {
      tmpRoot = Directory.systemTemp.createTempSync('webui_storage_test');
      webUIDir = Directory('${tmpRoot.path}/web-ui');

      final settingsController = SettingsController(MockSettingsService());
      await settingsController.loadSettings();
      storage = _UserSkinStorage(settingsController);
      storage.debugInitWithWebUIDir(webUIDir);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tmpRoot.path,
          );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
    });

    test(
      'concurrent skin checks share one future and allow another check',
      () async {
        final blocked = _BlockedUpdateStorage(
          SettingsController(MockSettingsService()),
        );
        blocked.debugInitWithWebUIDir(webUIDir);
        final first = blocked.updateAllSkins();
        final second = blocked.updateAllSkins();
        try {
          expect(blocked.downloadCalls, 1);
          expect(blocked.updateCheck.value, isNotNull);
        } finally {
          blocked.completion.complete();
          await Future.wait([first, second]);
        }
        expect(blocked.updateCheck.value, isNull);
        await blocked.updateAllSkins();
        expect(blocked.downloadCalls, 2);
      },
    );

    Directory makeSkinSource(String version) {
      final dir = Directory('${tmpRoot.path}/src_$version');
      dir.createSync(recursive: true);
      File('${dir.path}/skin-manifest.json').writeAsStringSync(
        jsonEncode({
          'id': 'test.skin',
          'name': 'Test Skin',
          'version': version,
        }),
      );
      File('${dir.path}/index.html').writeAsStringSync('<html>$version</html>');
      return dir;
    }

    String installedIdFor(String manifestId) => storage.installedSkins
        .singleWhere((skin) => skin.manifestId == manifestId)
        .id;

    String installedVersion(String id) {
      final manifest = File('${webUIDir.path}/$id/skin-manifest.json');
      final json =
          jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
      return json['version'] as String;
    }

    List<int> makeGitHubArchive() {
      final archive = Archive()
        ..addFile(
          ArchiveFile.string(
            'passione-dist/skin-manifest.json',
            jsonEncode({
              'id': 'passione-dist',
              'name': 'Passione',
              'version': '1.0.0',
            }),
          ),
        )
        ..addFile(
          ArchiveFile.string('passione-dist/index.html', '<html></html>'),
        );
      return ZipEncoder().encode(archive);
    }

    test('GitHub branch install persists source metadata', () async {
      final archive = makeGitHubArchive();
      var branchHeadRequests = 0;
      var branchGetRequests = 0;
      late DateTime before;
      late DateTime after;

      await http.runWithClient(
        () async {
          await storage.installFromGitHub('tadelv/passione', branch: 'dist');
          final id = installedIdFor('passione-dist');
          before = storage.getSkin(id)!.reaMetadata!.lastChecked!;

          await storage.updateAllSkins();
          after = storage.getSkin(id)!.reaMetadata!.lastChecked!;
        },
        () => MockClient((request) async {
          if (request.url.toString() !=
              'https://github.com/tadelv/passione/archive/refs/heads/dist.zip') {
            return http.Response('', 404);
          }
          if (request.method == 'HEAD') {
            branchHeadRequests++;
            return http.Response('', 200, headers: {'etag': 'branch-etag'});
          }
          branchGetRequests++;
          return http.Response.bytes(archive, 200);
        }),
      );

      expect(branchHeadRequests, 2);
      expect(branchGetRequests, 1);
      expect(after.isAfter(before), isTrue);

      final id = installedIdFor('passione-dist');
      final metadata = storage.getSkin(id)!.reaMetadata!;
      expect(metadata.sourceUrl, 'github_branch:tadelv/passione@dist');

      final persisted = jsonDecode(
        File('${webUIDir.path}/.rea_metadata.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(persisted[id]['sourceUrl'], 'github_branch:tadelv/passione@dist');
      expect(DateTime.parse(persisted[id]['lastChecked']), after);
    });

    test('install cleans up temporary directories', () async {
      final archive = makeGitHubArchive();

      await http.runWithClient(
        () => storage.installFromUrl('https://example.com/skin.zip'),
        () => MockClient((request) async {
          return http.Response.bytes(archive, 200);
        }),
      );

      final leftovers = tmpRoot
          .listSync()
          .whereType<Directory>()
          .where(
            (dir) =>
                dir.path.contains('webui_install') ||
                dir.path.contains('webui_extract'),
          )
          .toList();
      expect(leftovers, isEmpty);
    });

    test('URL install persists source metadata; updateAllSkins refreshes on '
        'ETag change', () async {
      final archive = makeGitHubArchive();
      var urlHeadRequests = 0;
      var urlGetRequests = 0;
      var etag = 'url-etag-v1';

      await http.runWithClient(
        () async {
          await storage.installFromUrl('https://example.com/skin.zip');
          final id = installedIdFor('passione-dist');

          final metadata = storage.getSkin(id)!.reaMetadata!;
          expect(metadata.sourceUrl, 'https://example.com/skin.zip');
          expect(metadata.etag, 'url-etag-v1');
          expect(storage.getSkin(id)!.isBundled, isFalse);
          expect(urlGetRequests, 1);

          await storage.updateAllSkins();
          expect(urlGetRequests, 1);

          etag = 'url-etag-v2';
          await storage.updateAllSkins();
          expect(urlGetRequests, 2);
          expect(storage.getSkin(id)!.reaMetadata!.etag, 'url-etag-v2');
        },
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url != 'https://example.com/skin.zip') {
            return http.Response('', 404);
          }
          if (request.method == 'HEAD') {
            urlHeadRequests++;
            return http.Response('', 200, headers: {'etag': etag});
          }
          urlGetRequests++;
          return http.Response.bytes(archive, 200, headers: {'etag': etag});
        }),
      );

      expect(urlHeadRequests, greaterThanOrEqualTo(2));
      final persisted = jsonDecode(
        File('${webUIDir.path}/.rea_metadata.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final id = installedIdFor('passione-dist');
      expect(persisted[id]['sourceUrl'], 'https://example.com/skin.zip');
    });

    test('GitHub release install tracks release; updateAllSkins picks up new '
        'releases and keeps the skin removable', () async {
      final archive = makeGitHubArchive();
      var apiGets = 0;
      var assetGets = 0;
      var releaseTag = 'v1.0.0';
      Map<String, dynamic> releaseBody() => {
        'tag_name': releaseTag,
        'name': 'Custom Skin $releaseTag',
        'published_at': '2026-01-01T00:00:00Z',
        'assets': [
          {
            'name': 'custom-skin.zip',
            'browser_download_url':
                'https://github.com/acme/custom-skin/releases/download/'
                '$releaseTag/custom-skin.zip',
            'size': 1234,
          },
        ],
      };

      await http.runWithClient(
        () async {
          await storage.installFromGitHubRelease('acme/custom-skin');
          final id = installedIdFor('passione-dist');

          var metadata = storage.getSkin(id)!.reaMetadata!;
          expect(metadata.sourceUrl, 'github_release:acme/custom-skin@v1.0.0');
          expect(storage.getSkin(id)!.isBundled, isFalse);
          expect(assetGets, 1);

          await storage.updateAllSkins();
          expect(assetGets, 1);

          releaseTag = 'v1.1.0';
          await storage.updateAllSkins();
          expect(assetGets, 2);
          metadata = storage.getSkin(id)!.reaMetadata!;
          expect(metadata.sourceUrl, 'github_release:acme/custom-skin@v1.1.0');
          expect(storage.getSkin(id)!.isBundled, isFalse);
        },
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url ==
              'https://api.github.com/repos/acme/custom-skin/releases/latest') {
            apiGets++;
            return http.Response(jsonEncode(releaseBody()), 200);
          }
          if (url.startsWith(
            'https://github.com/acme/custom-skin/releases/download/',
          )) {
            assetGets++;
            return http.Response.bytes(archive, 200);
          }
          return http.Response('', 404);
        }),
      );

      expect(apiGets, greaterThanOrEqualTo(2));
    });

    test('managed release asset and arbitrary URL requests stay distinct', () async {
      final archive = makeGitHubArchive();
      final seen = <http.Request>[];
      const assetUrl =
          'https://github.com/acme/custom-skin/releases/download/v1.0.0/'
          'custom-skin.zip';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      rootBundle.evict('skin_sources.json');
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = const StringCodec().decodeMessage(message);
        if (key != 'skin_sources.json') return null;
        return ByteData.sublistView(
          Uint8List.fromList(
            utf8.encode(
              jsonEncode([
                {
                  'type': 'github_release',
                  'repo': 'acme/custom-skin',
                  'asset': 'custom-skin.zip',
                },
              ]),
            ),
          ),
        );
      });
      addTearDown(() {
        messenger.setMockMessageHandler('flutter/assets', null);
        rootBundle.evict('skin_sources.json');
      });
      final settings = SettingsController(MockSettingsService());
      await settings.loadSettings();
      final managedStorage = WebUIStorage(settings, webUIDir: webUIDir);

      await http.runWithClient(
        () => managedStorage.checkRemoteBundledSkins(),
        () => MockClient((request) async {
          seen.add(request);
          final url = request.url.toString();
          if (url ==
              'https://api.github.com/repos/acme/custom-skin/releases/latest') {
            return http.Response(
              jsonEncode({
                'tag_name': 'v1.0.0',
                'name': 'Custom Skin v1.0.0',
                'published_at': '2026-01-01T00:00:00Z',
                'assets': [
                  {
                    'name': 'custom-skin.zip',
                    'browser_download_url': assetUrl,
                    'size': 1234,
                  },
                ],
              }),
              200,
            );
          }
          if (url == assetUrl) return http.Response.bytes(archive, 200);
          return http.Response('', 404);
        }),
      );

      final asset = seen.singleWhere(
        (request) => request.url.toString() == assetUrl,
      );
      expect(asset.headers['user-agent'], 'Decaid/${BuildInfo.version}');
      expect(asset.followRedirects, isFalse);

      seen.clear();
      await http.runWithClient(
        () => storage.installFromUrl('https://example.com/user-skin.zip'),
        () => MockClient((request) async {
          seen.add(request);
          return http.Response.bytes(archive, 200);
        }),
      );

      expect(seen.single.headers.containsKey('user-agent'), isFalse);
    });

    test('public GitHub release asset download identifies Decaid', () async {
      final archive = makeGitHubArchive();
      final seen = <http.Request>[];
      const assetUrl =
          'https://github.com/acme/custom-skin/releases/download/v1.0.0/'
          'custom-skin.zip';

      await http.runWithClient(
        () => storage.installFromGitHubRelease('acme/custom-skin'),
        () => MockClient((request) async {
          seen.add(request);
          final url = request.url.toString();
          if (url ==
              'https://api.github.com/repos/acme/custom-skin/releases/latest') {
            return http.Response(
              jsonEncode({
                'tag_name': 'v1.0.0',
                'name': 'Custom Skin v1.0.0',
                'published_at': '2026-01-01T00:00:00Z',
                'assets': [
                  {
                    'name': 'custom-skin.zip',
                    'browser_download_url': assetUrl,
                    'size': 1234,
                  },
                ],
              }),
              200,
            );
          }
          if (url == assetUrl) return http.Response.bytes(archive, 200);
          return http.Response('', 404);
        }),
      );

      final asset = seen.singleWhere(
        (request) => request.url.toString() == assetUrl,
      );
      expect(asset.headers['user-agent'], 'Decaid/${BuildInfo.version}');
      expect(
        asset.headers.keys.map((key) => key.toLowerCase()),
        isNot(contains('authorization')),
      );
    });

    test('GitHub release update preserves a specifically selected asset', () async {
      final archive = makeGitHubArchive();
      final requestedAssets = <String>[];
      var releaseTag = 'v1.0.0';
      Map<String, dynamic> releaseBody() => {
        'tag_name': releaseTag,
        'name': 'Custom Skin $releaseTag',
        'published_at': '2026-01-01T00:00:00Z',
        'assets': [
          {
            'name': 'first.zip',
            'browser_download_url':
                'https://github.com/acme/custom-skin/releases/download/'
                '$releaseTag/first.zip',
            'size': 100,
          },
          {
            'name': 'second.zip',
            'browser_download_url':
                'https://github.com/acme/custom-skin/releases/download/'
                '$releaseTag/second.zip',
            'size': 200,
          },
        ],
      };

      await http.runWithClient(
        () async {
          await storage.installFromGitHubRelease(
            'acme/custom-skin',
            assetName: 'second.zip',
          );
          final id = installedIdFor('passione-dist');
          expect(requestedAssets, [
            'https://github.com/acme/custom-skin/releases/download/'
                'v1.0.0/second.zip',
          ]);
          expect(
            storage.getSkin(id)!.reaMetadata!.releaseAssetName,
            'second.zip',
          );

          releaseTag = 'v1.1.0';
          await storage.updateAllSkins();
          expect(requestedAssets, [
            'https://github.com/acme/custom-skin/releases/download/'
                'v1.0.0/second.zip',
            'https://github.com/acme/custom-skin/releases/download/'
                'v1.1.0/second.zip',
          ]);
          expect(
            storage.getSkin(id)!.reaMetadata!.releaseAssetName,
            'second.zip',
          );
        },
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url ==
              'https://api.github.com/repos/acme/custom-skin/releases/latest') {
            return http.Response(jsonEncode(releaseBody()), 200);
          }
          if (url.startsWith(
            'https://github.com/acme/custom-skin/releases/download/',
          )) {
            requestedAssets.add(url);
            return http.Response.bytes(archive, 200);
          }
          return http.Response('', 404);
        }),
      );
    });

    test('GitHub release update preserves prerelease tracking', () async {
      final archive = makeGitHubArchive();
      final latestApiGets = <String>[];
      var releaseTag = 'v1.0.0-rc.1';
      Map<String, dynamic> releaseBody() => {
        'tag_name': releaseTag,
        'name': 'Custom Skin $releaseTag',
        'prerelease': true,
        'published_at': '2026-01-01T00:00:00Z',
        'assets': [
          {
            'name': 'custom-skin.zip',
            'browser_download_url':
                'https://github.com/acme/custom-skin/releases/download/'
                '$releaseTag/custom-skin.zip',
            'size': 1234,
          },
        ],
      };

      await http.runWithClient(
        () async {
          await storage.installFromGitHubRelease(
            'acme/custom-skin',
            includePrerelease: true,
          );
          final id = installedIdFor('passione-dist');
          expect(storage.getSkin(id)!.reaMetadata!.includePrerelease, isTrue);

          releaseTag = 'v1.1.0-rc.1';
          await storage.updateAllSkins();
          expect(
            latestApiGets.every((u) => u.endsWith('/releases')),
            isTrue,
            reason: 'prerelease updates must use the /releases endpoint',
          );
          expect(
            storage.getSkin(id)!.reaMetadata!.sourceUrl,
            'github_release:acme/custom-skin@v1.1.0-rc.1',
          );
          expect(storage.getSkin(id)!.reaMetadata!.includePrerelease, isTrue);
        },
        () => MockClient((request) async {
          final url = request.url.toString();
          if (url == 'https://api.github.com/repos/acme/custom-skin/releases' ||
              url ==
                  'https://api.github.com/repos/acme/custom-skin/releases/latest') {
            latestApiGets.add(url);
            return http.Response(
              url.endsWith('/releases')
                  ? jsonEncode([releaseBody()])
                  : jsonEncode(releaseBody()),
              200,
            );
          }
          if (url.startsWith(
            'https://github.com/acme/custom-skin/releases/download/',
          )) {
            return http.Response.bytes(archive, 200);
          }
          return http.Response('', 404);
        }),
      );
    });

    String writeSkinZip({
      required Map<String, Object?> manifest,
      Map<String, Object?>? fallbackManifest,
      String root = '',
      String fileName = 'vendor-bundle.zip',
    }) {
      String entryName(String name) => root.isEmpty ? name : '$root/$name';
      final archive = Archive()
        ..addFile(
          ArchiveFile.string(
            entryName('skin-manifest.json'),
            jsonEncode(manifest),
          ),
        )
        ..addFile(
          ArchiveFile.string(entryName('index.html'), '<html>skin</html>'),
        );
      if (fallbackManifest != null) {
        archive.addFile(
          ArchiveFile.string(
            entryName('manifest.json'),
            jsonEncode(fallbackManifest),
          ),
        );
      }
      final zipPath = '${tmpRoot.path}/$fileName';
      File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive));
      return zipPath;
    }

    test('installs a flat ZIP whose optional manifest fields are omitted '
        'under its declared id rather than its filename', () async {
      final zipPath = writeSkinZip(manifest: {'id': 'test.skin'});

      final skinId = await storage.installFromPath(zipPath);

      expect(skinId, isNot('test.skin'));
      expect(skinId, startsWith('test.skin--local-'));
      final skin = storage.getSkin(skinId)!;
      expect(skin.manifestId, 'test.skin');
      expect(skin.description, isNull);
      expect(skin.version, isNull);
    });

    test(
      'installs a wrapped ZIP whose optional manifest fields are null',
      () async {
        final zipPath = writeSkinZip(
          manifest: {
            'id': 'test.skin',
            'name': 'Studio',
            'description': null,
            'version': null,
          },
          root: 'studio-skin-main',
        );

        final skinId = await storage.installFromPath(zipPath);

        expect(skinId, isNot('test.skin'));
        expect(skinId, startsWith('test.skin--local-'));
        final skin = storage.getSkin(skinId)!;
        expect(skin.manifestId, 'test.skin');
        expect(skin.name, 'Studio');
        expect(skin.description, isNull);
        expect(skin.version, isNull);
      },
    );

    test('prefers skin-manifest.json over manifest.json', () async {
      final zipPath = writeSkinZip(
        manifest: {'id': 'primary.skin'},
        fallbackManifest: {'id': 'fallback.skin'},
      );

      final skinId = await storage.installFromPath(zipPath);

      expect(skinId, isNot('primary.skin'));
      expect(skinId, startsWith('primary.skin--local-'));
      expect(storage.getSkin(skinId)!.manifestId, 'primary.skin');
      expect(storage.installedSkins.single.manifestId, isNot('fallback.skin'));
    });

    test('rejects a manifest that declares a non-string known field', () async {
      final zipPath = writeSkinZip(manifest: {'id': 'test.skin', 'name': 7});

      await expectLater(
        storage.installFromPath(zipPath),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('"name"'),
          ),
        ),
      );
      expect(storage.getSkin('test.skin'), isNull);
    });

    test('overwriteIfExists:false leaves an existing skin untouched', () async {
      final firstId = await storage.installFromPath(
        makeSkinSource('0.1.33').path,
      );
      expect(installedVersion(firstId), '0.1.33');

      final secondId = await storage.installFromPath(
        makeSkinSource('0.1.31').path,
        overwriteIfExists: false,
      );
      expect(secondId, isNot(firstId));
      expect(installedVersion(firstId), '0.1.33');
      expect(installedVersion(secondId), '0.1.31');
    });

    test('a second local install creates an independent copy', () async {
      final firstId = await storage.installFromPath(
        makeSkinSource('0.1.31').path,
      );
      expect(installedVersion(firstId), '0.1.31');

      final secondId = await storage.installFromPath(
        makeSkinSource('0.1.33').path,
      );
      expect(secondId, isNot(firstId));
      expect(installedVersion(firstId), '0.1.31');
      expect(installedVersion(secondId), '0.1.33');
    });

    test('overwriteIfExists:false still installs when absent', () async {
      final id = await storage.installFromPath(
        makeSkinSource('0.1.31').path,
        overwriteIfExists: false,
      );
      expect(installedVersion(id), '0.1.31');
    });
  });
}
