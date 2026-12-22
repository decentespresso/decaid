import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shelf_plus/shelf_plus.dart';

class FakeWebUIStorage extends Fake implements WebUIStorage {
  Object? remoteError;
  bool installFromGitHubReleaseCalled = false;
  bool installFromGitHubCalled = false;
  bool installFromUrlCalled = false;
  String? adoptInstallationId;
  String installedId = 'alpha--fork';
  String installedManifestId = 'alpha';
  List<RemoteUpdateItemResult> updateResults = const [];
  final Map<String, String> skinPaths = {};

  @override
  bool isSkinInstalled(String skinId) => skinPaths.containsKey(skinId);

  @override
  String getSkinPath(String skinId) => skinPaths[skinId]!;

  @override
  Future<SkinInstallResult> installFromGitHubRelease(
    String repo, {
    String? assetName,
    bool includePrerelease = false,
    String? adoptInstallationId,
    bool installAsNewCopy = false,
  }) async {
    installFromGitHubReleaseCalled = true;
    this.adoptInstallationId = adoptInstallationId;
    if (remoteError != null) throw remoteError!;
    return SkinInstallResult(id: installedId, manifestId: installedManifestId);
  }

  @override
  Future<SkinInstallResult> installFromGitHub(
    String repo, {
    String branch = 'main',
    String? adoptInstallationId,
    bool installAsNewCopy = false,
  }) async {
    installFromGitHubCalled = true;
    this.adoptInstallationId = adoptInstallationId;
    if (remoteError != null) throw remoteError!;
    return SkinInstallResult(id: installedId, manifestId: installedManifestId);
  }

  @override
  Future<SkinInstallResult> installFromUrl(
    String url, {
    String? sourceIdentifier,
    String? releaseAssetName,
    bool? includePrerelease,
    String? adoptInstallationId,
  }) async {
    installFromUrlCalled = true;
    this.adoptInstallationId = adoptInstallationId;
    if (remoteError != null) throw remoteError!;
    return SkinInstallResult(id: installedId, manifestId: installedManifestId);
  }

  @override
  Future<void> updateAllSkins() async {
    if (remoteError != null) throw remoteError!;
  }

  @override
  Future<RemoteUpdateReport> checkForSkinUpdates() async {
    if (remoteError != null) throw remoteError!;
    return RemoteUpdateReport(updateResults);
  }
}

void main() {
  late FakeWebUIStorage fakeStorage;

  setUp(() {
    fakeStorage = FakeWebUIStorage();
  });

  Handler buildHandler() {
    final webUIHandler = WebUIHandler(
      storage: fakeStorage,
      service: WebUIService(),
    );
    final app = Router().plus;
    webUIHandler.addRoutes(app);
    return app.call;
  }

  Future<Response> sendPost(
    Handler handler,
    String path,
    Map<String, dynamic> body,
  ) async {
    return await handler(
      Request(
        'POST',
        Uri.parse('http://localhost$path'),
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'},
      ),
    );
  }

  group('WebUIHandler skin installation', () {
    group('installation endpoints', () {
      late Handler handler;

      setUp(() {
        handler = buildHandler();
      });

      test(
        'all online install routes return friendly connection errors',
        () async {
          fakeStorage.remoteError = const SocketException(
            'private host lookup',
          );
          for (final source in ['github-release', 'github-branch', 'url']) {
            final response = await sendPost(
              handler,
              '/api/v1/webui/skins/install/$source',
              {'repo': 'user/repo', 'url': 'https://example.test/skin.zip'},
            );
            expect(response.statusCode, 500);
            expect(
              jsonDecode(await response.readAsString())['error'],
              "Couldn't install the skin. Check your internet connection and try again.",
            );
          }
        },
      );

      test('POST /api/v1/webui/skins/install/github-release calls storage and '
          'returns its exact installation identity', () async {
        final response = await sendPost(
          handler,
          '/api/v1/webui/skins/install/github-release',
          {'repo': 'user/repo', 'adoptInstallationId': 'orphan'},
        );
        expect(response.statusCode, 200);
        expect(fakeStorage.installFromGitHubReleaseCalled, isTrue);
        expect(fakeStorage.adoptInstallationId, 'orphan');
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(body['id'], 'alpha--fork');
        expect(body['manifestId'], 'alpha');
        expect(body['repo'], 'user/repo');
      });

      test('POST /api/v1/webui/skins/install/github-branch calls storage, '
          'forwards adoption and returns its installation identity', () async {
        final response = await sendPost(
          handler,
          '/api/v1/webui/skins/install/github-branch',
          {
            'repo': 'user/repo',
            'branch': 'dist',
            'adoptInstallationId': 'orphan',
          },
        );
        expect(response.statusCode, 200);
        expect(fakeStorage.installFromGitHubCalled, isTrue);
        expect(fakeStorage.adoptInstallationId, 'orphan');
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(body['id'], 'alpha--fork');
        expect(body['manifestId'], 'alpha');
        expect(body['branch'], 'dist');
      });

      test('POST /api/v1/webui/skins/install/url calls storage, forwards '
          'adoption and returns its installation identity', () async {
        final response = await sendPost(
          handler,
          '/api/v1/webui/skins/install/url',
          {
            'url': 'https://example.com/skin.zip',
            'adoptInstallationId': 'orphan',
          },
        );
        expect(response.statusCode, 200);
        expect(fakeStorage.installFromUrlCalled, isTrue);
        expect(fakeStorage.adoptInstallationId, 'orphan');
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(body['id'], 'alpha--fork');
        expect(body['manifestId'], 'alpha');
      });

      test('all install routes reject an unsafe adoptInstallationId as 400 '
          'before calling storage', () async {
        for (final source in ['github-release', 'github-branch', 'url']) {
          final response = await sendPost(
            handler,
            '/api/v1/webui/skins/install/$source',
            {
              'repo': 'user/repo',
              'url': 'https://example.com/skin.zip',
              'adoptInstallationId': '../escape',
            },
          );
          expect(response.statusCode, 400);
        }
        expect(fakeStorage.installFromGitHubReleaseCalled, isFalse);
        expect(fakeStorage.installFromGitHubCalled, isFalse);
        expect(fakeStorage.installFromUrlCalled, isFalse);
      });

      test('URL install logs redact query secrets', () async {
        final records = <String>[];
        final previousLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        final subscription = Logger.root.onRecord.listen((record) {
          records.add('${record.message} ${record.error ?? ''}');
        });
        addTearDown(() async {
          await subscription.cancel();
          Logger.root.level = previousLevel;
        });

        final response = await sendPost(
          handler,
          '/api/v1/webui/skins/install/url',
          {'url': 'https://example.com/skin.zip?token=top-secret-token'},
        );

        expect(response.statusCode, 200);
        expect(records, isNot(contains(contains('top-secret-token'))));
      });

      test(
        'POST /api/v1/webui/skins/update returns per-item outcomes',
        () async {
          fakeStorage.updateResults = [
            const RemoteUpdateItemResult(
              item: 'acme/updated',
              status: RemoteUpdateStatus.updated,
            ),
            const RemoteUpdateItemResult(
              item: 'acme/current',
              status: RemoteUpdateStatus.alreadyCurrent,
            ),
            const RemoteUpdateItemResult(
              item: 'acme/broken',
              status: RemoteUpdateStatus.failed,
              error: SocketException('offline'),
            ),
          ];

          final response = await handler(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/webui/skins/update'),
            ),
          );
          expect(response.statusCode, 200);
          final body =
              jsonDecode(await response.readAsString()) as Map<String, dynamic>;
          expect(body['message'], 'Skin update check completed');
          final results = (body['results'] as List)
              .cast<Map<String, dynamic>>();
          expect(results.map((result) => result['item']), [
            'acme/updated',
            'acme/current',
            'acme/broken',
          ]);
          expect(results.map((result) => result['status']), [
            'updated',
            'alreadyCurrent',
            'failed',
          ]);
          expect(results.first.containsKey('error'), isFalse);
          expect(results[1].containsKey('error'), isFalse);
          expect(
            results.last['error'],
            'Check your internet connection and try again.',
          );
        },
      );

      test(
        'POST /api/v1/webui/skins/update reports a failed check as 500',
        () async {
          fakeStorage.remoteError = const SocketException('offline');

          final response = await handler(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/webui/skins/update'),
            ),
          );

          expect(response.statusCode, 500);
          expect(
            jsonDecode(await response.readAsString())['error'],
            "Couldn't check for skin updates. Check your internet connection "
            'and try again.',
          );
        },
      );
    });
  });

  group('WebUIHandler skin assets', () {
    test('serves skin assets but never the host installation marker', () async {
      final root = Directory.systemTemp.createTempSync('skin_assets_handler');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final skinRoot = Directory('${root.path}/alpha')..createSync();
      fakeStorage.skinPaths['alpha'] = skinRoot.path;
      File('${skinRoot.path}/index.html')
          .writeAsStringSync('<html>alpha</html>');
      File('${skinRoot.path}/.rea_installation_id')
          .writeAsStringSync('host-secret');
      final nested = Directory('${skinRoot.path}/assets')..createSync();
      File('${nested.path}/.rea_installation_id')
          .writeAsStringSync('nested-secret');
      final handler = buildHandler();

      final ok = await handler(
        Request(
          'GET',
          Uri.parse(
            'http://localhost/api/v1/webui/skin-assets/alpha/index.html',
          ),
        ),
      );
      expect(ok.statusCode, 200);
      expect(await ok.readAsString(), '<html>alpha</html>');

      for (final path in [
        '/.rea_installation_id',
        '/%2Erea_installation_id',
        '/.REA_INSTALLATION_ID',
        '/assets/.rea_installation_id',
        '/./.rea_installation_id',
      ]) {
        final response = await handler(
          Request(
            'GET',
            Uri.parse('http://localhost/api/v1/webui/skin-assets/alpha$path'),
          ),
        );
        expect(response.statusCode, 404, reason: path);
        expect(await response.readAsString(), isNot(contains('secret')));
      }
    });
  });
}
