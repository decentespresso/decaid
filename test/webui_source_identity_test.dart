import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/util/remote_error.dart';
import 'package:reaprime/src/util/remote_update_exception.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import 'helpers/mock_settings_service.dart';

const _sourcesAsset = 'skin_sources.json';
const _bundledManifestAsset = 'assets/bundled_skins/manifest.json';

const _configuredSources = [
  {'type': 'github_release', 'repo': 'acme/release-skin', 'skinId': 'alpha'},
];

const _advice =
    'A GitHub release repository can provide one skin, and a GitHub branch '
    'one skin per branch. Remove the extra skin and install it again from '
    'its own repository or branch.';

Uint8List _skinZip({
  required String id,
  String version = '1.0.0',
  String? root,
  String html = 'skin',
}) {
  final directory = root ?? id;
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        '$directory/skin-manifest.json',
        jsonEncode({'id': id, 'name': id, 'version': version}),
      ),
    )
    ..addFile(
      ArchiveFile.string('$directory/index.html', '<html>$html</html>'),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _Asset {
  _Asset({
    required this.name,
    required this.id,
    this.version = '1.0.0',
    this.html = 'skin',
  });

  final String name;
  final String id;
  final String version;
  final String html;
}

class _Release {
  _Release({
    required this.tag,
    required this.id,
    this.version = '1.0.0',
    this.html = 'skin',
    List<_Asset>? assets,
  }) : assets =
           assets ??
           [_Asset(name: 'skin.zip', id: id, version: version, html: html)];

  final String tag;
  final String id;
  final String version;
  final String html;
  final List<_Asset> assets;
}

class _Branch {
  _Branch({required this.id, this.etag = 'branch-etag-1'});

  String id;
  String etag;
}

class _UrlAsset {
  _UrlAsset({required this.id, this.etag, this.lastModified});

  String id;
  String? etag;
  String? lastModified;
}

class _GitHub {
  final Map<String, _Release> releases = {};
  final Map<String, _Branch> branches = {};
  final Map<String, _UrlAsset> urls = {};
  final List<String> requests = [];
  final Map<String, Completer<void>> downloadGates = {};
  final Map<String, void Function()> downloadStartHooks = {};
  final Map<String, void Function()> downloadFinishHooks = {};
  final Map<String, int> downloadFailures = {};
  int downloadCount = 0;

  int get downloadRequests => requests
      .where((request) => request.contains('/releases/download/'))
      .length;

  MockClient get client => MockClient(_handle);

  Future<void> _awaitDownload(String url) async {
    downloadCount++;
    downloadStartHooks[url]?.call();
    final gate = downloadGates[url];
    if (gate != null) await gate.future;
  }

  Future<http.Response> _handle(http.Request request) async {
    final url = request.url.toString();
    requests.add('${request.method} $url');

    final direct = urls[url];
    if (direct != null) {
      final headers = {
        if (direct.etag != null) 'etag': direct.etag!,
        if (direct.lastModified != null) 'last-modified': direct.lastModified!,
      };
      if (request.method == 'HEAD') {
        return http.Response('', 200, headers: headers);
      }
      await _awaitDownload(url);
      final failure = downloadFailures[url];
      if (failure != null) return http.Response('failed', failure);
      final response = http.Response.bytes(
        _skinZip(id: direct.id),
        200,
        headers: headers,
      );
      downloadFinishHooks[url]?.call();
      return response;
    }

    final releaseApi = RegExp(
      r'^https://api\.github\.com/repos/([^/]+)/([^/]+)/releases/latest$',
    ).firstMatch(url);
    if (releaseApi != null) {
      final release =
          releases[_repoKey(releaseApi.group(1)!, releaseApi.group(2)!)];
      if (release == null) return http.Response('not found', 404);
      final repo = '${releaseApi.group(1)}/${releaseApi.group(2)}';
      return http.Response(
        jsonEncode({
          'tag_name': release.tag,
          'name': '${release.id} ${release.tag}',
          'published_at': '2026-01-01T00:00:00Z',
          'assets': [
            for (final asset in release.assets)
              {
                'name': asset.name,
                'browser_download_url':
                    'https://github.com/$repo/releases/download/${release.tag}/'
                    '${asset.name}',
                'size': 1234,
              },
          ],
        }),
        200,
      );
    }

    final asset = RegExp(
      r'^https://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/(.+)$',
    ).firstMatch(url);
    if (asset != null) {
      final release = releases[_repoKey(asset.group(1)!, asset.group(2)!)];
      final name = asset.group(4)!;
      final download = release?.assets
          .where((candidate) => candidate.name == name)
          .firstOrNull;
      if (download == null) return http.Response('not found', 404);
      await _awaitDownload(url);
      final failure = downloadFailures[url];
      if (failure != null) return http.Response('failed', failure);
      final response = http.Response.bytes(
        _skinZip(
          id: download.id,
          version: download.version,
          html: download.html,
        ),
        200,
      );
      downloadFinishHooks[url]?.call();
      return response;
    }

    final archiveUrl = RegExp(
      r'^https://github\.com/([^/]+)/([^/]+)/archive/refs/heads/(.+)\.zip$',
    ).firstMatch(url);
    if (archiveUrl != null) {
      final branch =
          branches['${_repoKey(archiveUrl.group(1)!, archiveUrl.group(2)!)}'
              '@${archiveUrl.group(3)!}'];
      if (branch == null) return http.Response('not found', 404);
      if (request.method == 'HEAD') {
        return http.Response('', 200, headers: {'etag': branch.etag});
      }
      await _awaitDownload(url);
      final failure = downloadFailures[url];
      if (failure != null) return http.Response('failed', failure);
      final response = http.Response.bytes(
        _skinZip(id: branch.id),
        200,
        headers: {'etag': branch.etag},
      );
      downloadFinishHooks[url]?.call();
      return response;
    }

    return http.Response('not found: $url', 404);
  }

  static String _repoKey(String owner, String repo) =>
      '${owner.toLowerCase()}/${repo.toLowerCase()}';
}

class _UserSkinStorage extends WebUIStorage {
  _UserSkinStorage(super.settingsController, {super.webUIDir});

  @override
  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() async =>
      const [];
}

Map<String, String> _snapshot(Directory directory) {
  if (!directory.existsSync()) return const {};
  final entries = <String, String>{};
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File) continue;
    final stat = entity.statSync();
    entries[p.relative(entity.path, from: directory.path)] =
        '${stat.size}|${stat.modified.microsecondsSinceEpoch}|'
        '${base64Encode(entity.readAsBytesSync())}';
  }
  return entries;
}

void _installSkin(
  Directory root,
  String id, {
  String version = '1.0.0',
  String? directory,
}) {
  final directoryPath = '${root.path}/${directory ?? id}';
  final skinDirectory = Directory(directoryPath)..createSync(recursive: true);
  File(
    '${skinDirectory.path}/skin-manifest.json',
  ).writeAsStringSync(jsonEncode({'id': id, 'name': id, 'version': version}));
  File('${skinDirectory.path}/index.html')
      .writeAsStringSync('<html>$id</html>');
}

Map<String, Object?> _metadata(String skinId, String sourceUrl) => {
  'skinId': skinId,
  'sourceUrl': sourceUrl,
  'installedAt': '2026-01-01T00:00:00.000',
  'lastChecked': '2026-01-02T00:00:00.000',
};

void _writeMetadata(Directory root, Map<String, Object?> metadata) {
  File('${root.path}/.rea_metadata.json')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(metadata));
}

String _readMetadataFile(Directory root) =>
    File('${root.path}/.rea_metadata.json').readAsStringSync();

Map<String, dynamic> _readMetadata(Directory root) =>
    jsonDecode(_readMetadataFile(root)) as Map<String, dynamic>;

void _writeRemoteBundledRegistry(Directory root, List<String> skinIds) {
  File('${root.path}/.remote_bundled_registry.json')
      .writeAsStringSync(jsonEncode(skinIds));
}

List<String> _readRemoteBundledRegistry(Directory root) => (jsonDecode(
  File('${root.path}/.remote_bundled_registry.json').readAsStringSync(),
) as List).cast<String>();

String _skinFile(Directory root, String skinId, String name) =>
    File('${root.path}/$skinId/$name').readAsStringSync();

String _assetUrl(String repo, String tag, String asset) =>
    'https://github.com/$repo/releases/download/$tag/$asset';

String _archiveUrl(String repo, String branch) =>
    'https://github.com/$repo/archive/refs/heads/$branch.zip';

void _completeOnce(Completer<void> completer) {
  if (!completer.isCompleted) completer.complete();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory tempRoot;
  late _GitHub github;
  late List<Map<String, dynamic>> configuredSources;
  late List<String> bundledAssetSkinIds;
  late Map<String, Uint8List> bundledAssetArchives;

  Future<WebUIStorage> openStorage({SettingsController? settings}) async {
    final storage = _UserSkinStorage(
      settings ?? SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    return storage;
  }

  Future<WebUIStorage> openBundledStorage() async {
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    return storage;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('decaid_skin_source');
    tempRoot = Directory.systemTemp.createTempSync('decaid_skin_source_tmp');
    github = _GitHub();
    configuredSources = [..._configuredSources];
    bundledAssetSkinIds = <String>[];
    bundledAssetArchives = <String, Uint8List>{};
    rootBundle.evict(_sourcesAsset);
    rootBundle.evict(_bundledManifestAsset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = const StringCodec().decodeMessage(message);
          final archive = bundledAssetArchives[key];
          if (archive != null) return ByteData.sublistView(archive);
          final Object? payload;
          switch (key) {
            case _sourcesAsset:
              payload = configuredSources;
            case _bundledManifestAsset:
              payload = bundledAssetSkinIds;
            default:
              payload = null;
          }
          if (payload == null) return null;
          return ByteData.sublistView(
            Uint8List.fromList(utf8.encode(jsonEncode(payload))),
          );
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempRoot.path,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    rootBundle.evict(_sourcesAsset);
    rootBundle.evict(_bundledManifestAsset);
    if (root.existsSync()) root.deleteSync(recursive: true);
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  test('a GitHub release repository cannot provide a second skin id and the '
      'rejection keeps the installed skin intact', () async {
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    final storage = await openStorage(settings: settings);
    github.releases['acme/release-skin'] = _Release(tag: 'v1.0.0', id: 'alpha');

    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/release-skin'),
      () => github.client,
    );
    expect(storage.getSkin('alpha'), isNotNull);
    await storage.setDefaultSkin('alpha');

    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);

    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'beta',
      version: '2.0.0',
    );

    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.installFromGitHubRelease('acme/release-skin');
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    final expectedMessage =
        'GitHub release repository "acme/release-skin" provides the '
        'installed skin "alpha", but the downloaded package declares a '
        'different skin id ("beta"). $_advice';
    expect(error, isA<UserFacingFormatException>());
    expect((error! as UserFacingFormatException).message, expectedMessage);
    expect(
      remoteErrorMessage(error!, action: 'install the skin'),
      "Couldn't install the skin. $expectedMessage",
    );

    expect(storage.getSkin('beta'), isNull);
    expect(_snapshot(Directory('${root.path}/beta')), isEmpty);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
    expect(
      root.listSync().map((entity) => p.basename(entity.path)).toList()..sort(),
      ['.rea_metadata.json', 'alpha'],
    );
    expect(tempRoot.listSync(), isEmpty);
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.defaultSkin?.id, 'alpha');
  });

  test(
    'a GitHub branch cannot provide a second skin id through its archive URL',
    () async {
      final storage = await openStorage();
      github.branches['acme/branch-skin@dist'] = _Branch(id: 'alpha');

      await http.runWithClient(
        () => storage.installFromGitHub('acme/branch-skin', branch: 'dist'),
        () => github.client,
      );
      expect(storage.getSkin('alpha'), isNotNull);

      final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
      final metadataBefore = _readMetadataFile(root);

      github.branches['acme/branch-skin@dist'] = _Branch(
        id: 'beta',
        etag: 'branch-etag-2',
      );

      Object? error;
      await http.runWithClient(() async {
        try {
          await storage.installFromUrl(
            'https://github.com/acme/branch-skin/archive/refs/heads/dist.zip',
          );
        } catch (e) {
          error = e;
        }
      }, () => github.client);

      expect(error, isA<UserFacingFormatException>());
      expect(
        (error! as UserFacingFormatException).message,
        'GitHub branch "acme/branch-skin@dist" provides the installed skin '
        '"alpha", but the downloaded package declares a different skin id '
        '("beta"). $_advice',
      );
      expect(storage.getSkin('beta'), isNull);
      expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
      expect(_readMetadataFile(root), metadataBefore);
    },
  );

  test('different branches of one repository provide different skins while a '
      'branch name stays case sensitive', () async {
    final storage = await openStorage();
    github.branches['acme/multi-skin@dist'] = _Branch(id: 'alpha');
    github.branches['acme/multi-skin@beta'] = _Branch(id: 'beta');
    github.branches['acme/multi-skin@Dist'] = _Branch(id: 'gamma');

    await http.runWithClient(() async {
      await storage.installFromGitHub('Acme/Multi-Skin', branch: 'dist');
      await storage.installFromGitHub('acme/multi-skin', branch: 'beta');
      await storage.installFromGitHub('acme/multi-skin', branch: 'Dist');
    }, () => github.client);

    expect(storage.installedSkins.map((skin) => skin.id).toList()..sort(), [
      'alpha',
      'beta',
      'gamma',
    ]);
    expect(
      storage.getSkin('gamma')!.reaMetadata!.sourceUrl,
      'github_branch:acme/multi-skin@Dist',
    );
  });

  test(
    'reinstalling and updating the same skin from its existing release source '
    'still works across a restart and a differently cased repository',
    () async {
      var storage = await openStorage();
      github.releases['acme/release-skin'] = _Release(
        tag: 'v1.0.0',
        id: 'alpha',
      );

      await http.runWithClient(() async {
        await storage.installFromGitHubRelease('Acme/Release-Skin');
        await storage.installFromGitHubRelease('acme/release-skin');
      }, () => github.client);
      expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);

      github.releases['acme/release-skin'] = _Release(
        tag: 'v1.1.0',
        id: 'alpha',
        version: '1.1.0',
      );

      storage = await openStorage();
      await http.runWithClient(
        () => storage.updateAllSkins(),
        () => github.client,
      );

      expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
      expect(storage.getSkin('alpha')!.version, '1.1.0');
      expect(
        storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
        'github_release:acme/release-skin@v1.1.0',
      );
    },
  );

  test('a remotely bundled release source keeps its installed identity and '
      'rejects a package that declares another skin id', () async {
    final storage = await openBundledStorage();
    github.releases['acme/release-skin'] = _Release(tag: 'v1.0.0', id: 'alpha');

    await http.runWithClient(
      () => storage.updateAllSkins(),
      () => github.client,
    );
    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);

    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.updateAllSkins();
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    expect(error, isA<RemoteUpdateException>());
    final message = remoteErrorMessage(
      error!,
      action: 'check for skin updates',
    );
    expect(
      message,
      "Couldn't check for skin updates. GitHub release repository "
      '"acme/release-skin" provides the installed skin "alpha", but the '
      'downloaded package declares a different skin id ("beta"). $_advice',
    );
    expect(storage.getSkin('beta'), isNull);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('legacy ambiguous source associations are reported as conflicts before '
      'and after a restart without touching cache or files', () async {
    _installSkin(root, 'alpha');
    _installSkin(root, 'beta');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:Acme/Unmanaged-Skin@v1.0.0'),
      'beta': _metadata('beta', 'github_release:Acme/Unmanaged-Skin@v1.0.0'),
    });
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final betaFiles = _snapshot(Directory('${root.path}/beta'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/unmanaged-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
    );

    const conflict =
        'GitHub release repository "Acme/Unmanaged-Skin" is already the '
        'source of more than one installed skin ("alpha", "beta"), so an '
        'update cannot be matched to one skin. $_advice';

    for (final attempt in [1, 2]) {
      final storage = await openStorage();
      Object? error;
      await http.runWithClient(() async {
        try {
          await storage.updateAllSkins();
        } catch (e) {
          error = e;
        }
      }, () => github.client);

      expect(error, isA<RemoteUpdateException>(), reason: 'attempt $attempt');
      expect(
        github.requests,
        isEmpty,
        reason: 'attempt $attempt must not download before reporting',
      );
      expect(
        (error! as RemoteUpdateException).failures
            .map((failure) => remoteErrorReason(failure.error))
            .toSet(),
        {conflict},
        reason: 'attempt $attempt',
      );
      expect(_readMetadataFile(root), metadataBefore);
      expect(
        _snapshot(Directory('${root.path}/alpha')),
        alphaFiles,
        reason: 'attempt $attempt',
      );
      expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
      expect(storage.getSkin('alpha'), isNotNull);
    }
  });

  test(
    'a conflicting source does not stop an unrelated skin from updating',
    () async {
      final storage = await openStorage();
      github.releases['acme/good-skin'] = _Release(
        tag: 'v1.0.0',
        id: 'good-skin',
      );
      github.releases['acme/release-skin'] = _Release(
        tag: 'v1.0.0',
        id: 'alpha',
      );

      await http.runWithClient(() async {
        await storage.installFromGitHubRelease('acme/good-skin');
        await storage.installFromGitHubRelease('acme/release-skin');
      }, () => github.client);

      github.releases['acme/good-skin'] = _Release(
        tag: 'v1.1.0',
        id: 'good-skin',
        version: '1.1.0',
      );
      github.releases['acme/release-skin'] = _Release(
        tag: 'v2.0.0',
        id: 'beta',
      );

      final alphaFiles = _snapshot(Directory('${root.path}/alpha'));

      await http.runWithClient(() async {
        final report = await storage.checkForSkinUpdates();
        expect(report.results.map((result) => result.item).toList(), [
          'good-skin',
          'alpha',
        ]);
        final good = report.results.firstWhere(
          (result) => result.item == 'good-skin',
        );
        expect(good.status, RemoteUpdateStatus.updated);
        final failed = report.results.firstWhere(
          (result) => result.item == 'alpha',
        );
        expect(failed.status, RemoteUpdateStatus.failed);
        expect(
          remoteErrorReason(failed.error!),
          contains('declares a different skin id ("beta")'),
        );

        await expectLater(
          storage.updateAllSkins(),
          throwsA(isA<RemoteUpdateException>()),
        );
      }, () => github.client);

      expect(storage.getSkin('good-skin')!.version, '1.1.0');
      expect(storage.getSkin('beta'), isNull);
      expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    },
  );

  test('legacy release source metadata without a release tag is the same '
      'source as its tagged representation', () async {
    _installSkin(root, 'alpha');
    _installSkin(root, 'beta');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/unmanaged-skin'),
      'beta': _metadata('beta', 'github_release:acme/unmanaged-skin@v1.0.0'),
    });
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/unmanaged-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
    );

    final storage = await openStorage();
    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.updateAllSkins();
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    expect(error, isA<RemoteUpdateException>());
    expect(
      (error! as RemoteUpdateException).failures
          .map((failure) => remoteErrorReason(failure.error))
          .toSet(),
      {
        'GitHub release repository "acme/unmanaged-skin" is already the '
            'source of more than one installed skin ("alpha", "beta"), so an '
            'update cannot be matched to one skin. $_advice',
      },
    );
    expect(github.requests, isEmpty);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('legacy branch source metadata without a branch is the same source as '
      'its main branch representation', () async {
    _installSkin(root, 'alpha');
    _installSkin(root, 'beta');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_branch:acme/branch-skin'),
      'beta': _metadata('beta', 'github_branch:acme/branch-skin@main'),
    });
    final metadataBefore = _readMetadataFile(root);
    github.branches['acme/branch-skin@main'] = _Branch(id: 'alpha');

    final storage = await openStorage();
    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.updateAllSkins();
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    expect(error, isA<RemoteUpdateException>());
    expect(
      (error! as RemoteUpdateException).failures
          .map((failure) => remoteErrorReason(failure.error))
          .toSet(),
      {
        'GitHub branch "acme/branch-skin@main" is already the source of more '
            'than one installed skin ("alpha", "beta"), so an update cannot '
            'be matched to one skin. $_advice',
      },
    );
    expect(github.requests, isEmpty);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('a single legacy source without a tag or branch still updates its '
      'skin', () async {
    _installSkin(root, 'alpha');
    _installSkin(root, 'beta');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin'),
      'beta': _metadata('beta', 'github_branch:acme/branch-skin'),
    });
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.1.0',
      id: 'alpha',
      version: '1.1.0',
    );
    github.branches['acme/branch-skin@main'] = _Branch(id: 'beta');

    final storage = await openStorage();
    await http.runWithClient(
      () => storage.updateAllSkins(),
      () => github.client,
    );

    expect(storage.getSkin('alpha')!.version, '1.1.0');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/release-skin@v1.1.0',
    );
    expect(
      storage.getSkin('beta')!.reaMetadata!.sourceUrl,
      'github_branch:acme/branch-skin@main',
    );
  });

  test('default initialization rejects a remotely bundled release that '
      'declares another skin id and keeps the installed skin', () async {
    _installSkin(root, 'alpha');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    final storage = WebUIStorage(settings, webUIDir: root);
    await http.runWithClient(() => storage.initialize(), () => github.client);

    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
    expect(storage.defaultSkin?.id, 'alpha');
    expect(Directory('${root.path}/beta').existsSync(), isFalse);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
    expect(tempRoot.listSync(), isEmpty);
  });

  test('default initialization reports ambiguous legacy release associations '
      'instead of installing a package', () async {
    configuredSources = [
      ..._configuredSources,
      {'type': 'github_release', 'repo': 'acme/unmanaged-skin'},
    ];
    _installSkin(root, 'alpha');
    _installSkin(root, 'beta');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:Acme/Unmanaged-Skin@v1.0.0'),
      'beta': _metadata('beta', 'github_release:Acme/Unmanaged-Skin@v1.0.0'),
    });
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final betaFiles = _snapshot(Directory('${root.path}/beta'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/unmanaged-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'gamma',
    );

    const conflict =
        'GitHub release repository "acme/unmanaged-skin" is already the '
        'source of more than one installed skin ("alpha", "beta"), so an '
        'update cannot be matched to one skin. $_advice';

    final storage = WebUIStorage(settings, webUIDir: root);
    await http.runWithClient(() => storage.initialize(), () => github.client);

    expect(
      github.requests.where((request) => request.contains('acme/release-skin')),
      isNotEmpty,
      reason: 'startup checks every configured remote source',
    );
    expect(
      github.requests.where(
        (request) => request.contains('acme/unmanaged-skin'),
      ),
      isEmpty,
    );
    final results = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(results.map((result) => result.item).toList(), [
      'acme/release-skin',
      'acme/unmanaged-skin',
    ]);
    final ambiguous = results.singleWhere(
      (result) => result.item == 'acme/unmanaged-skin',
    );
    expect(ambiguous.status, RemoteUpdateStatus.failed);
    expect(remoteErrorReason(ambiguous.error!), conflict);
    expect(
      github.requests.where(
        (request) => request.contains('acme/unmanaged-skin'),
      ),
      isEmpty,
      reason: 'the ambiguous configured source is rejected before any request',
    );
    expect(storage.installedSkins.map((skin) => skin.id).toList()..sort(), [
      'alpha',
      'beta',
    ]);
    expect(storage.defaultSkin?.id, 'beta');
    expect(Directory('${root.path}/gamma').existsSync(), isFalse);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('concurrent installations of two release assets from one repository '
      'are serialized so only one skin id is installed', () async {
    final storage = await openStorage();
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      assets: [
        _Asset(name: 'alpha.zip', id: 'alpha'),
        _Asset(name: 'beta.zip', id: 'beta'),
      ],
    );
    final alphaUrl = _assetUrl('acme/release-skin', 'v1.0.0', 'alpha.zip');
    final alphaStarted = Completer<void>();
    final alphaGate = Completer<void>();
    github.downloadStartHooks[alphaUrl] = () => _completeOnce(alphaStarted);
    github.downloadGates[alphaUrl] = alphaGate;

    Map<String, String> alphaFiles = const {};
    String metadataAfterAlpha = '';

    await http.runWithClient(() async {
      final alphaInstall = storage.installFromGitHubRelease(
        'acme/release-skin',
        assetName: 'alpha.zip',
      );
      await alphaStarted.future;
      final betaInstall = expectLater(
        storage.installFromGitHubRelease(
          'acme/release-skin',
          assetName: 'beta.zip',
        ),
        throwsA(
          isA<UserFacingFormatException>().having(
            (error) => error.message,
            'message',
            'GitHub release repository "acme/release-skin" provides the '
                'installed skin "alpha", but the downloaded package declares '
                'a different skin id ("beta"). $_advice',
          ),
        ),
      );

      alphaGate.complete();
      await alphaInstall;
      alphaFiles = _snapshot(Directory('${root.path}/alpha'));
      metadataAfterAlpha = _readMetadataFile(root);
      await betaInstall;
    }, () => github.client);

    expect(
      github.requests.where((request) => request.contains(alphaUrl)),
      hasLength(1),
    );
    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
    expect(Directory('${root.path}/beta').existsSync(), isFalse);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataAfterAlpha);
  });

  test('a queued installation from the same release source reinstalls the '
      'bound skin once the first installation finishes', () async {
    final storage = await openStorage();
    github.releases['acme/release-skin'] = _Release(tag: 'v1.0.0', id: 'alpha');
    final skinUrl = _assetUrl('acme/release-skin', 'v1.0.0', 'skin.zip');
    final started = Completer<void>();
    final gate = Completer<void>();
    github.downloadStartHooks[skinUrl] = () => _completeOnce(started);
    github.downloadGates[skinUrl] = gate;

    await http.runWithClient(() async {
      final first = storage.installFromGitHubRelease('acme/release-skin');
      await started.future;
      final second = storage.installFromGitHubRelease('acme/release-skin');
      gate.complete();
      await Future.wait([first, second]);
    }, () => github.client);

    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/release-skin@v1.0.0',
    );
  });

  test('a failed installation releases its source so a queued installation '
      'from the same source proceeds', () async {
    final storage = await openStorage();
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      assets: [
        _Asset(name: 'alpha.zip', id: 'alpha'),
        _Asset(name: 'alpha-next.zip', id: 'alpha', version: '2.0.0'),
      ],
    );
    final alphaUrl = _assetUrl('acme/release-skin', 'v1.0.0', 'alpha.zip');
    final started = Completer<void>();
    final gate = Completer<void>();
    github.downloadStartHooks[alphaUrl] = () => _completeOnce(started);
    github.downloadGates[alphaUrl] = gate;
    github.downloadFailures[alphaUrl] = 500;

    await http.runWithClient(() async {
      final failing = expectLater(
        storage.installFromGitHubRelease(
          'acme/release-skin',
          assetName: 'alpha.zip',
        ),
        throwsA(isA<RemoteServiceException>()),
      );
      await started.future;
      final queued = storage.installFromGitHubRelease(
        'acme/release-skin',
        assetName: 'alpha-next.zip',
      );
      gate.complete();
      await failing;
      await queued;
    }, () => github.client);

    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/release-skin@v1.0.0',
    );
  });

  test('concurrent installations from one branch source are serialized so '
      'only one skin id is installed', () async {
    final storage = await openStorage();
    final branch = _Branch(id: 'alpha');
    github.branches['acme/branch-skin@dist'] = branch;
    final archiveUrl = _archiveUrl('acme/branch-skin', 'dist');
    final started = Completer<void>();
    final gate = Completer<void>();
    github.downloadStartHooks[archiveUrl] = () => _completeOnce(started);
    github.downloadGates[archiveUrl] = gate;
    github.downloadFinishHooks[archiveUrl] = () {
      branch.id = 'beta';
      branch.etag = 'branch-etag-2';
    };

    await http.runWithClient(() async {
      final first = storage.installFromGitHub(
        'acme/branch-skin',
        branch: 'dist',
      );
      await started.future;
      final second = expectLater(
        storage.installFromGitHub('acme/branch-skin', branch: 'dist'),
        throwsA(
          isA<UserFacingFormatException>().having(
            (error) => error.message,
            'message',
            'GitHub branch "acme/branch-skin@dist" provides the installed '
                'skin "alpha", but the downloaded package declares a '
                'different skin id ("beta"). $_advice',
          ),
        ),
      );
      gate.complete();
      await first;
      await second;
    }, () => github.client);

    expect(Directory('${root.path}/beta').existsSync(), isFalse);
    expect(storage.getSkin('alpha'), isNotNull);
  });

  test('concurrent installations from different branches of one repository '
      'are not serialized against each other', () async {
    final storage = await openStorage();
    github.branches['acme/multi-skin@dist'] = _Branch(id: 'alpha');
    github.branches['acme/multi-skin@beta'] = _Branch(id: 'beta');
    final distUrl = _archiveUrl('acme/multi-skin', 'dist');
    final betaUrl = _archiveUrl('acme/multi-skin', 'beta');
    final distStarted = Completer<void>();
    final betaStarted = Completer<void>();
    final distGate = Completer<void>();
    final betaGate = Completer<void>();
    github.downloadStartHooks[distUrl] = () => _completeOnce(distStarted);
    github.downloadStartHooks[betaUrl] = () => _completeOnce(betaStarted);
    github.downloadGates[distUrl] = distGate;
    github.downloadGates[betaUrl] = betaGate;

    await http.runWithClient(() async {
      final dist = storage.installFromGitHub('acme/multi-skin', branch: 'dist');
      final beta = storage.installFromGitHub('acme/multi-skin', branch: 'beta');
      await Future.wait([distStarted.future, betaStarted.future]);
      distGate.complete();
      betaGate.complete();
      await Future.wait([dist, beta]);
    }, () => github.client);

    expect(
      File('${root.path}/alpha/index.html').existsSync(),
      isTrue,
      reason: 'the dist branch install completes',
    );
    expect(
      File('${root.path}/beta/index.html').existsSync(),
      isTrue,
      reason: 'the beta branch install completes',
    );
    expect(
      tempRoot.listSync(),
      isEmpty,
      reason: 'temporary download directories are cleaned up',
    );
  });

  test('a published release source keeps rejecting a second skin id while the '
      'installed-skin cache is stale', () async {
    final storage = await openStorage();
    github.releases['acme/release-skin'] = _Release(tag: 'v1.0.0', id: 'alpha');

    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/release-skin'),
      () => github.client,
    );
    expect(storage.getSkin('alpha'), isNotNull);

    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);

    final parked = Directory('${root.path}/alpha')
        .renameSync('${tempRoot.path}/alpha');
    await storage.downloadRemoteSkinsAndRescan();
    parked.renameSync('${root.path}/alpha');
    expect(
      storage.getSkin('alpha'),
      isNull,
      reason: 'the installed-skin cache predates the restored directory',
    );

    github.releases['acme/release-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.installFromGitHubRelease('acme/release-skin');
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    final expectedMessage =
        'GitHub release repository "acme/release-skin" provides the '
        'installed skin "alpha", but the downloaded package declares a '
        'different skin id ("beta"). $_advice';
    expect(error, isA<UserFacingFormatException>());
    expect((error! as UserFacingFormatException).message, expectedMessage);
    expect(storage.getSkin('beta'), isNull);
    expect(_snapshot(Directory('${root.path}/beta')), isEmpty);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('metadata for a deleted skin does not block another skin id from an '
      'unconfigured source', () async {
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/unmanaged-skin@v1.0.0'),
    });
    github.releases['acme/unmanaged-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'beta',
    );

    final storage = await openStorage();
    expect(storage.getSkin('alpha'), isNull);

    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/unmanaged-skin'),
      () => github.client,
    );

    expect(storage.getSkin('beta'), isNotNull);
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    expect(
      storage.getSkin('beta')!.reaMetadata!.sourceUrl,
      'github_release:acme/unmanaged-skin@v1.0.0',
    );
  });

  test('reinstalling a branch source whose directory was deleted restores the '
      'skin even when its ETag is unchanged', () async {
    final storage = await openStorage();
    github.branches['acme/branch-skin@dist'] = _Branch(id: 'alpha');

    await http.runWithClient(
      () => storage.installFromGitHub('acme/branch-skin', branch: 'dist'),
      () => github.client,
    );
    final alphaIndex = File('${root.path}/alpha/index.html').readAsStringSync();
    final alphaManifest = File('${root.path}/alpha/skin-manifest.json')
        .readAsStringSync();

    Directory('${root.path}/alpha').deleteSync(recursive: true);
    final metadataBefore = _readMetadataFile(root);
    expect(metadataBefore, contains('github_branch:acme/branch-skin@dist'));

    final restarted = await openStorage();
    expect(restarted.getSkin('alpha'), isNull);
    expect(_readMetadataFile(root), metadataBefore);

    await http.runWithClient(
      () => restarted.installFromGitHub('acme/branch-skin', branch: 'dist'),
      () => github.client,
    );

    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      alphaIndex,
      reason: 'the deleted branch install is restored',
    );
    expect(
      File('${root.path}/alpha/skin-manifest.json').readAsStringSync(),
      alphaManifest,
    );
    expect(restarted.getSkin('alpha'), isNotNull);
    expect(
      restarted.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_branch:acme/branch-skin@dist',
    );
    expect(tempRoot.listSync(), isEmpty);
  });

  test('a deleted branch install does not block a changed package from '
      'installing its new skin id', () async {
    final storage = await openStorage();
    github.branches['acme/branch-skin@dist'] = _Branch(id: 'alpha');

    await http.runWithClient(
      () => storage.installFromGitHub('acme/branch-skin', branch: 'dist'),
      () => github.client,
    );
    expect(storage.getSkin('alpha'), isNotNull);
    Directory('${root.path}/alpha').deleteSync(recursive: true);

    github.branches['acme/branch-skin@dist'] = _Branch(
      id: 'beta',
      etag: 'branch-etag-2',
    );

    final restarted = await openStorage();
    expect(restarted.getSkin('alpha'), isNull);

    await http.runWithClient(
      () => restarted.installFromGitHub('acme/branch-skin', branch: 'dist'),
      () => github.client,
    );

    expect(
      File('${root.path}/beta/index.html').readAsStringSync(),
      '<html>skin</html>',
    );
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    expect(restarted.getSkin('beta'), isNotNull);
    expect(
      restarted.getSkin('beta')!.reaMetadata!.sourceUrl,
      'github_branch:acme/branch-skin@dist',
    );
    expect(tempRoot.listSync(), isEmpty);
  });

  test('a renamed skin directory whose manifest declares the bound id still '
      'blocks a conflicting package after a restart', () async {
    _installSkin(root, 'alpha', directory: 'alpha-copy');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    final alphaFiles = _snapshot(Directory('${root.path}/alpha-copy'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    final storage = await openStorage();
    expect(p.basename(storage.getSkin('alpha')!.path), 'alpha-copy');

    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.installFromGitHubRelease('acme/release-skin');
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    final expectedMessage =
        'GitHub release repository "acme/release-skin" provides the '
        'installed skin "alpha", but the downloaded package declares a '
        'different skin id ("beta"). $_advice';
    expect(error, isA<UserFacingFormatException>());
    expect((error! as UserFacingFormatException).message, expectedMessage);
    expect(storage.getSkin('beta'), isNull);
    expect(_snapshot(Directory('${root.path}/beta')), isEmpty);
    expect(_snapshot(Directory('${root.path}/alpha-copy')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('a renamed installed package that cannot be inspected still blocks '
      'another skin id from its source', () async {
    _installSkin(root, 'alpha', directory: 'alpha-copy');
    File('${root.path}/alpha-copy/skin-manifest.json')
        .writeAsStringSync('{ not json');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    final alphaFiles = _snapshot(Directory('${root.path}/alpha-copy'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    final storage = await openStorage();
    expect(
      storage.getSkin('alpha'),
      isNull,
      reason: 'the installed-skin cache cannot read the package',
    );

    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.installFromGitHubRelease('acme/release-skin');
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    final expectedMessage =
        'GitHub release repository "acme/release-skin" provides the '
        'installed skin "alpha", but the downloaded package declares a '
        'different skin id ("beta"). $_advice';
    expect(error, isA<UserFacingFormatException>());
    expect((error! as UserFacingFormatException).message, expectedMessage);
    expect(storage.getSkin('beta'), isNull);
    expect(_snapshot(Directory('${root.path}/beta')), isEmpty);
    expect(_snapshot(Directory('${root.path}/alpha-copy')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('an installed package that cannot be inspected still blocks another '
      'skin id from its source', () async {
    _installSkin(root, 'alpha');
    File('${root.path}/alpha/skin-manifest.json')
        .writeAsStringSync('{ not json');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    final storage = await openStorage();
    expect(
      storage.getSkin('alpha'),
      isNull,
      reason: 'the installed-skin cache cannot read the package',
    );

    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.installFromGitHubRelease('acme/release-skin');
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    final expectedMessage =
        'GitHub release repository "acme/release-skin" provides the '
        'installed skin "alpha", but the downloaded package declares a '
        'different skin id ("beta"). $_advice';
    expect(error, isA<UserFacingFormatException>());
    expect((error! as UserFacingFormatException).message, expectedMessage);
    expect(storage.getSkin('beta'), isNull);
    expect(_snapshot(Directory('${root.path}/beta')), isEmpty);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
  });

  test(
    'legacy Nova and NSX bindings on the configured release source are '
    'detached before startup updates and the NSX copy still advances',
    () async {
      _installSkin(root, 'alpha', version: '1.0.0');
      _installSkin(root, 'beta', version: '0.2.2');
      _writeMetadata(root, {
        'beta': _metadata(
          'beta',
          'github_release:acme/release-skin@nova-v0.2.2',
        ),
        'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
      });
      _writeRemoteBundledRegistry(root, ['alpha', 'beta']);
      final settings = SettingsController(MockSettingsService());
      await settings.setDefaultSkinId('beta');
      final betaFiles = _snapshot(Directory('${root.path}/beta'));
      github.releases['acme/release-skin'] = _Release(
        tag: 'v2.0.0',
        id: 'alpha',
        version: '2.0.0',
        html: 'alpha-2',
      );

      final storage = WebUIStorage(settings, webUIDir: root);
      await http.runWithClient(() => storage.initialize(), () => github.client);

      expect(
        _skinFile(root, 'alpha', 'skin-manifest.json'),
        '{"id":"alpha","name":"alpha","version":"2.0.0"}',
      );
      expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
      expect(storage.getSkin('alpha')!.version, '2.0.0');
      expect(storage.getSkin('alpha')!.isBundled, isTrue);

      expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
      expect(
        _skinFile(root, 'beta', 'skin-manifest.json'),
        '{"id":"beta","name":"beta","version":"0.2.2"}',
      );
      expect(storage.getSkin('beta')!.version, '0.2.2');
      expect(storage.getSkin('beta')!.reaMetadata, isNull);
      expect(storage.getSkin('beta')!.isBundled, isFalse);
      expect(storage.isSkinInstalled('beta'), isTrue);
      expect(settings.defaultSkinId, 'beta');
      expect(storage.defaultSkin!.id, 'beta');

      final metadata = _readMetadata(root);
      expect(metadata.keys.toList(), ['alpha']);
      expect(
        metadata['alpha']['sourceUrl'],
        'github_release:acme/release-skin@v2.0.0',
      );
      expect(_readRemoteBundledRegistry(root), ['alpha']);
      await expectLater(storage.removeSkin('alpha'), throwsA(isA<Exception>()));
      expect(tempRoot.listSync(), isEmpty);
    },
  );

  test('a legacy Nova-only binding becomes a local orphan while the missing '
      'NSX copy installs from the configured release source', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final betaFiles = _snapshot(Directory('${root.path}/beta'));
    github.releases['acme/release-skin'] = _Release(
      tag: 'v0.4.4',
      id: 'alpha',
      version: '0.4.4',
      html: 'alpha-4',
    );

    final storage = WebUIStorage(settings, webUIDir: root);
    await http.runWithClient(() => storage.initialize(), () => github.client);

    expect(storage.getSkin('alpha')!.version, '0.4.4');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-4</html>');
    expect(_readMetadata(root).keys.toList(), ['alpha']);
    expect(_readRemoteBundledRegistry(root), ['alpha']);
    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
    expect(storage.getSkin('beta')!.reaMetadata, isNull);
    expect(storage.getSkin('beta')!.isBundled, isFalse);
    expect(settings.defaultSkinId, 'beta');
    expect(storage.defaultSkin!.id, 'beta');
  });

  test('an NSX-only binding on the configured release source is untouched and '
      'keeps updating and removal protection', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['alpha']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );

    final storage = WebUIStorage(settings, webUIDir: root);
    await http.runWithClient(() => storage.initialize(), () => github.client);

    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(
      _readMetadata(root)['alpha']['sourceUrl'],
      'github_release:acme/release-skin@v2.0.0',
    );
    expect(_readRemoteBundledRegistry(root), ['alpha']);
    expect(storage.getSkin('alpha')!.isBundled, isTrue);
    await expectLater(storage.removeSkin('alpha'), throwsA(isA<Exception>()));
    expect(settings.defaultSkinId, 'alpha');
  });

  test('the detached legacy Nova copy can be removed through the normal '
      'removal path', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['alpha', 'beta']);

    final storage = await openStorage();
    expect(storage.getSkin('beta')!.isBundled, isFalse);

    await storage.removeSkin('beta');

    expect(storage.getSkin('beta'), isNull);
    expect(Directory('${root.path}/beta').existsSync(), isFalse);
    expect(_readMetadata(root).containsKey('beta'), isFalse);
    expect(storage.getSkin('alpha'), isNotNull);
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha</html>');
  });

  test('the legacy detachment runs at startup without a network and stays '
      'idempotent across restarts', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['alpha', 'beta']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final betaFiles = _snapshot(Directory('${root.path}/beta'));

    final storage = WebUIStorage(settings, webUIDir: root);
    await http.runWithClient(() => storage.initialize(), () => github.client);

    final metadataAfterFirstStart = _readMetadataFile(root);
    expect(_readMetadata(root).keys.toList(), ['alpha']);
    expect(_readRemoteBundledRegistry(root), ['alpha']);
    expect(storage.getSkin('alpha')!.version, '1.0.0');
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
    expect(settings.defaultSkinId, 'beta');
    expect(storage.getSkin('beta')!.reaMetadata, isNull);

    final restarted = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await http.runWithClient(() => restarted.initialize(), () => github.client);

    expect(_readMetadataFile(root), metadataAfterFirstStart);
    expect(_readRemoteBundledRegistry(root), ['alpha']);
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
    expect(restarted.getSkin('beta')!.reaMetadata, isNull);
  });

  test(
    'a failed Nova reinstall keeps its files, source and remote bundled '
    'classification while a successful one reconciles the classification',
    () async {
      _installSkin(root, 'beta', version: '0.2.2');
      _writeMetadata(root, {
        'beta': _metadata(
          'beta',
          'github_release:acme/legacy-nova-skin@v1.0.0',
        ),
      });
      _writeRemoteBundledRegistry(root, ['beta']);
      final settings = SettingsController(MockSettingsService());
      await settings.setDefaultSkinId('beta');
      final storage = await openStorage(settings: settings);

      final betaFiles = _snapshot(Directory('${root.path}/beta'));
      final metadataBefore = _readMetadataFile(root);
      final registryBefore = _readRemoteBundledRegistry(root);
      expect(storage.getSkin('beta')!.isBundled, isTrue);

      github.releases['acme/nova-skin'] = _Release(
        tag: 'v3.0.0',
        id: 'beta',
        version: '3.0.0',
        html: 'beta-3',
      );
      final failingUrl = _assetUrl('acme/nova-skin', 'v3.0.0', 'skin.zip');
      github.downloadFailures[failingUrl] = 500;

      Object? error;
      await http.runWithClient(() async {
        try {
          await storage.installFromGitHubRelease('acme/nova-skin');
        } catch (e) {
          error = e;
        }
      }, () => github.client);

      expect(error, isA<RemoteServiceException>());
      expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
      expect(_readMetadataFile(root), metadataBefore);
      expect(_readRemoteBundledRegistry(root), registryBefore);
      expect(storage.getSkin('beta')!.isBundled, isTrue);
      await expectLater(storage.removeSkin('beta'), throwsA(isA<Exception>()));
      expect(_readRemoteBundledRegistry(root), registryBefore);

      github.downloadFailures.remove(failingUrl);
      await http.runWithClient(
        () => storage.installFromGitHubRelease('acme/nova-skin'),
        () => github.client,
      );

      expect(storage.getSkin('beta')!.version, '3.0.0');
      expect(_skinFile(root, 'beta', 'index.html'), '<html>beta-3</html>');
      expect(
        _readMetadata(root)['beta']['sourceUrl'],
        'github_release:acme/nova-skin@v3.0.0',
      );
      expect(_readRemoteBundledRegistry(root), isEmpty);
      expect(storage.getSkin('beta')!.isBundled, isFalse);
      expect(settings.defaultSkinId, 'beta');

      github.releases['acme/nova-skin'] = _Release(
        tag: 'v4.0.0',
        id: 'beta',
        version: '4.0.0',
        html: 'beta-4',
      );
      final report = await http.runWithClient(
        () => storage.checkForSkinUpdates(),
        () => github.client,
      );
      final advanced = report.results.singleWhere((r) => r.item == 'beta');
      expect(advanced.status, RemoteUpdateStatus.updated);
      expect(storage.getSkin('beta')!.version, '4.0.0');
      expect(_skinFile(root, 'beta', 'index.html'), '<html>beta-4</html>');

      await storage.removeSkin('beta');
      expect(Directory('${root.path}/beta').existsSync(), isFalse);
    },
  );

  test('a direct Nova reinstall from a new repository replaces the detached '
      'orphan without removing it first', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['alpha', 'beta']);
    final storage = await openStorage();
    expect(storage.getSkin('beta')!.reaMetadata, isNull);

    github.releases['acme/nova-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'beta',
      version: '3.0.0',
      html: 'beta-3',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/nova-skin'),
      () => github.client,
    );

    expect(storage.getSkin('beta')!.version, '3.0.0');
    expect(_skinFile(root, 'beta', 'index.html'), '<html>beta-3</html>');
    expect(
      _readMetadata(root)['beta']['sourceUrl'],
      'github_release:acme/nova-skin@v3.0.0',
    );
    expect(storage.getSkin('beta')!.isBundled, isFalse);
    expect(storage.getSkin('alpha')!.isBundled, isTrue);
    expect(
      _readMetadata(root)['alpha']['sourceUrl'],
      'github_release:acme/release-skin@v1.0.0',
    );
  });

  test('the configured skin id wins over the latest release, install order, '
      'release tag and repository case', () async {
    final freshRoot = Directory.systemTemp.createTempSync('decaid_skin_fresh');
    addTearDown(() {
      if (freshRoot.existsSync()) freshRoot.deleteSync(recursive: true);
    });
    github.releases['acme/release-skin'] = _Release(
      tag: 'nova-v0.2.2',
      id: 'beta',
      version: '0.2.2',
      html: 'beta-2',
    );

    final fresh = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: freshRoot,
    );
    await fresh.initialize(downloadRemote: false);

    Object? error;
    await http.runWithClient(() async {
      try {
        await fresh.installFromGitHubRelease('Acme/Release-Skin');
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    final expectedMessage =
        'GitHub release repository "Acme/Release-Skin" provides the '
        'installed skin "alpha", but the downloaded package declares a '
        'different skin id ("beta"). $_advice';
    expect(error, isA<UserFacingFormatException>());
    expect((error! as UserFacingFormatException).message, expectedMessage);
    expect(fresh.getSkin('beta'), isNull);
    expect(freshRoot.listSync(), isEmpty);

    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:Acme/Release-Skin@Nova-V0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final betaFiles = _snapshot(Directory('${root.path}/beta'));

    final storage = await openBundledStorage();
    expect(storage.getSkin('beta')!.reaMetadata, isNull);
    expect(storage.getSkin('beta')!.isBundled, isFalse);
    expect(_readRemoteBundledRegistry(root), isEmpty);

    final servingNova = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(servingNova.single.item, 'acme/release-skin');
    expect(servingNova.single.status, RemoteUpdateStatus.failed);
    expect(
      remoteErrorReason(servingNova.single.error!),
      'GitHub release repository "acme/release-skin" provides the installed '
      'skin "alpha", but the downloaded package declares a different skin '
      'id ("beta"). $_advice',
    );
    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);

    github.releases['acme/release-skin'] = _Release(
      tag: 'v0.4.4',
      id: 'alpha',
      version: '0.4.4',
      html: 'alpha-4',
    );
    final servingNsx = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(servingNsx.single.status, RemoteUpdateStatus.updated);
    expect(storage.getSkin('alpha')!.version, '0.4.4');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-4</html>');
    expect(_readMetadata(root).keys.toList(), ['alpha']);
    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
  });

  test('an already valid alternate Nova source is left untouched and keeps '
      'updating', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'Nova-skin', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
      'Nova-skin': _metadata(
        'Nova-skin',
        'github_release:acme/nova-skin@v1.0.0',
      ),
    });
    _writeRemoteBundledRegistry(root, ['Nova-skin']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('Nova-skin');
    final novaFiles = _snapshot(Directory('${root.path}/Nova-skin'));
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    github.releases['acme/nova-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'Nova-skin',
      version: '2.0.0',
      html: 'nova-2',
    );

    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    expect(_readRemoteBundledRegistry(root), isEmpty);
    expect(_readMetadataFile(root), metadataBefore);
    expect(_snapshot(Directory('${root.path}/Nova-skin')), novaFiles);
    expect(storage.getSkin('Nova-skin')!.isBundled, isFalse);
    expect(
      storage.getSkin('Nova-skin')!.reaMetadata!.sourceUrl,
      'github_release:acme/nova-skin@v1.0.0',
    );
    expect(settings.defaultSkinId, 'Nova-skin');
    expect(storage.defaultSkin!.id, 'Nova-skin');

    final restarted = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await restarted.initialize(downloadRemote: false);
    expect(_readRemoteBundledRegistry(root), isEmpty);
    expect(_readMetadataFile(root), metadataBefore);
    expect(restarted.getSkin('Nova-skin')!.isBundled, isFalse);

    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );
    expect(report.results.map((result) => result.item).toList(), [
      'acme/release-skin',
      'Nova-skin',
    ]);
    expect(report.results.map((result) => result.status).toList(), [
      RemoteUpdateStatus.updated,
      RemoteUpdateStatus.updated,
    ]);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(storage.getSkin('Nova-skin')!.version, '2.0.0');
    expect(_skinFile(root, 'Nova-skin', 'index.html'), '<html>nova-2</html>');
    expect(
      _readMetadata(root)['Nova-skin']['sourceUrl'],
      'github_release:acme/nova-skin@v2.0.0',
    );

    await storage.removeSkin('Nova-skin');
    expect(storage.getSkin('Nova-skin'), isNull);
    expect(Directory('${root.path}/Nova-skin').existsSync(), isFalse);
    expect(_readMetadata(root).containsKey('Nova-skin'), isFalse);
    expect(storage.getSkin('alpha'), isNotNull);
  });

  test('a stale Nova remote bundled marker is cleared when its recorded source '
      'is an independent branch and unrelated markers stay', () async {
    _installSkin(root, 'Nova-skin', version: '1.0.0');
    _installSkin(root, 'gamma', version: '1.0.0');
    _writeMetadata(root, {
      'Nova-skin': _metadata('Nova-skin', 'github_branch:acme/nova-skin@dist'),
      'gamma': _metadata('gamma', 'github_release:acme/other-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['Nova-skin', 'gamma']);
    final novaFiles = _snapshot(Directory('${root.path}/Nova-skin'));
    final metadataBefore = _readMetadataFile(root);

    final storage = await openStorage();

    expect(_readRemoteBundledRegistry(root), ['gamma']);
    expect(_readMetadataFile(root), metadataBefore);
    expect(_snapshot(Directory('${root.path}/Nova-skin')), novaFiles);
    expect(storage.getSkin('Nova-skin')!.isBundled, isFalse);
    expect(
      storage.getSkin('Nova-skin')!.reaMetadata!.sourceUrl,
      'github_branch:acme/nova-skin@dist',
    );
    expect(storage.getSkin('gamma')!.isBundled, isTrue);
    await expectLater(storage.removeSkin('gamma'), throwsA(isA<Exception>()));

    await storage.removeSkin('Nova-skin');
    expect(Directory('${root.path}/Nova-skin').existsSync(), isFalse);
    expect(_readRemoteBundledRegistry(root), ['gamma']);
  });

  test('a Nova remote bundled marker is kept while its recorded source is a '
      'configured remote source', () async {
    configuredSources = [
      ..._configuredSources,
      {
        'type': 'github_release',
        'repo': 'acme/nova-skin',
        'skinId': 'Nova-skin',
      },
    ];
    _installSkin(root, 'Nova-skin', version: '1.0.0');
    _writeMetadata(root, {
      'Nova-skin': _metadata(
        'Nova-skin',
        'github_release:acme/nova-skin@v1.0.0',
      ),
    });
    _writeRemoteBundledRegistry(root, ['Nova-skin']);
    final metadataBefore = _readMetadataFile(root);

    final storage = await openStorage();

    expect(_readRemoteBundledRegistry(root), ['Nova-skin']);
    expect(_readMetadataFile(root), metadataBefore);
    expect(storage.getSkin('Nova-skin')!.isBundled, isTrue);
    await expectLater(
      storage.removeSkin('Nova-skin'),
      throwsA(isA<Exception>()),
    );
  });

  test('a Nova remote bundled marker is kept when its recorded source cannot '
      'be resolved', () async {
    _installSkin(root, 'Nova-skin', version: '1.0.0');
    _writeMetadata(root, {
      'Nova-skin': _metadata(
        'Nova-skin',
        'https://skins.example.com/nova-skin.zip',
      ),
    });
    _writeRemoteBundledRegistry(root, ['Nova-skin', 'omega']);
    final metadataBefore = _readMetadataFile(root);

    final storage = await openStorage();

    expect(_readRemoteBundledRegistry(root), ['Nova-skin', 'omega']);
    expect(_readMetadataFile(root), metadataBefore);
    expect(storage.getSkin('Nova-skin')!.isBundled, isTrue);
    await expectLater(
      storage.removeSkin('Nova-skin'),
      throwsA(isA<Exception>()),
    );
  });

  test('a Nova remote bundled marker is kept when its source metadata is '
      'missing', () async {
    _installSkin(root, 'Nova-skin', version: '1.0.0');
    _writeRemoteBundledRegistry(root, ['Nova-skin']);

    final storage = await openStorage();

    expect(_readRemoteBundledRegistry(root), ['Nova-skin']);
    expect(storage.getSkin('Nova-skin')!.reaMetadata, isNull);
    expect(storage.getSkin('Nova-skin')!.isBundled, isTrue);
    await expectLater(
      storage.removeSkin('Nova-skin'),
      throwsA(isA<Exception>()),
    );
  });

  test('unrelated remote bundled and asset seeded skins keep their update and '
      'removal protection', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      version: '0.9.0',
    );
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'gamma', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
      'gamma': _metadata('gamma', 'github_release:acme/other-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['alpha', 'asset-skin', 'gamma']);
    final gammaFiles = _snapshot(Directory('${root.path}/gamma'));
    final gammaMetadata = _readMetadataFile(root);
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );

    final storage = await openBundledStorage();

    expect(_skinFile(root, 'asset-skin', 'index.html'), '<html>skin</html>');
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
    expect(storage.getSkin('alpha')!.isBundled, isTrue);
    expect(storage.getSkin('gamma')!.isBundled, isTrue);
    expect(_snapshot(Directory('${root.path}/gamma')), gammaFiles);
    expect(_readMetadataFile(root), gammaMetadata);
    expect(_readRemoteBundledRegistry(root), ['alpha', 'asset-skin', 'gamma']);
    await expectLater(storage.removeSkin('gamma'), throwsA(isA<Exception>()));
    await expectLater(
      storage.removeSkin('asset-skin'),
      throwsA(isA<Exception>()),
    );

    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/release-skin'),
      () => github.client,
    );

    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(storage.getSkin('alpha')!.isBundled, isTrue);
    expect(_readRemoteBundledRegistry(root), ['alpha', 'asset-skin', 'gamma']);
  });

  test('the shipped configuration pins the released manifest id of every '
      'remote release source', () async {
    final shipped = (jsonDecode(File(_sourcesAsset).readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();

    expect(
      {for (final entry in shipped) entry['repo']: entry['skinId']},
      {
        'decentespresso/streamline-js': 'streamline.js',
        'tadelv/passione': 'passione',
        'rotium/OverDose': 'overdose',
        'giladger/Beanie': 'beanie',
        'NilsBruch/NSX': 'NSX-skin',
        'Sabotage1/WorkFlow-Skin': 'workflow-skin',
        'decentespresso/insight-js': 'insight',
      },
    );
  });

  test('a third skin id bound to the configured NSX release source is '
      'detached while NSX-skin keeps updating', () async {
    configuredSources = [
      ..._configuredSources,
      {'type': 'github_release', 'repo': 'NilsBruch/NSX', 'skinId': 'NSX-skin'},
    ];
    _installSkin(root, 'NSX-skin', version: '0.4.4');
    _installSkin(root, 'Nova-skin', version: '0.2.2');
    _installSkin(root, 'third-party', version: '0.1.0');
    _writeMetadata(root, {
      'NSX-skin': _metadata('NSX-skin', 'github_release:NilsBruch/NSX@v0.4.4'),
      'Nova-skin': _metadata(
        'Nova-skin',
        'github_release:NilsBruch/NSX@nova-v0.2.2',
      ),
      'third-party': _metadata(
        'third-party',
        'github_release:NilsBruch/NSX@v0.3.0',
      ),
    });
    _writeRemoteBundledRegistry(root, ['NSX-skin', 'Nova-skin', 'third-party']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('third-party');
    final firstPartyFiles = _snapshot(Directory('${root.path}/NSX-skin'));
    final detachedFiles = {
      'Nova-skin': _snapshot(Directory('${root.path}/Nova-skin')),
      'third-party': _snapshot(Directory('${root.path}/third-party')),
    };

    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    expect(_readMetadata(root).keys.toList(), ['NSX-skin']);
    expect(_readRemoteBundledRegistry(root), ['NSX-skin']);
    for (final skinId in detachedFiles.keys) {
      expect(
        _snapshot(Directory('${root.path}/$skinId')),
        detachedFiles[skinId],
      );
      expect(storage.getSkin(skinId)!.reaMetadata, isNull);
      expect(storage.getSkin(skinId)!.isBundled, isFalse);
    }
    expect(settings.defaultSkinId, 'third-party');
    expect(storage.defaultSkin!.id, 'third-party');
    expect(storage.getSkin('NSX-skin')!.isBundled, isTrue);
    expect(_snapshot(Directory('${root.path}/NSX-skin')), firstPartyFiles);

    final metadataAfterFirstStart = _readMetadataFile(root);
    final restarted = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await restarted.initialize(downloadRemote: false);

    expect(_readMetadataFile(root), metadataAfterFirstStart);
    expect(_readRemoteBundledRegistry(root), ['NSX-skin']);
    for (final skinId in detachedFiles.keys) {
      expect(
        _snapshot(Directory('${root.path}/$skinId')),
        detachedFiles[skinId],
      );
      expect(restarted.getSkin(skinId)!.reaMetadata, isNull);
    }

    github.releases['nilsbruch/nsx'] = _Release(
      tag: 'v0.5.0',
      id: 'NSX-skin',
      version: '0.5.0',
      html: 'nsx-5',
    );
    final report = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(
      report.singleWhere((result) => result.item == 'NilsBruch/NSX').status,
      RemoteUpdateStatus.updated,
    );
    expect(storage.getSkin('NSX-skin')!.version, '0.5.0');
    expect(_skinFile(root, 'NSX-skin', 'index.html'), '<html>nsx-5</html>');
    expect(
      _skinFile(root, 'NSX-skin', 'skin-manifest.json'),
      contains('0.5.0'),
    );
    for (final skinId in detachedFiles.keys) {
      expect(
        _snapshot(Directory('${root.path}/$skinId')),
        detachedFiles[skinId],
      );
    }
  });

  test('two extra ids bound to a second shipped release source are detached '
      'while its pinned skin keeps updating', () async {
    final passione =
        (jsonDecode(File(_sourcesAsset).readAsStringSync()) as List)
            .cast<Map<String, dynamic>>()
            .singleWhere((entry) => entry['repo'] == 'tadelv/passione');
    expect(passione['skinId'], 'passione');
    configuredSources = [..._configuredSources, passione];
    _installSkin(root, 'passione', version: '0.9.7');
    _installSkin(root, 'passione-legacy', version: '0.1.0');
    _installSkin(root, 'passione-nightly', version: '0.0.1');
    _writeMetadata(root, {
      'passione': _metadata(
        'passione',
        'github_release:tadelv/passione@v0.9.7',
      ),
      'passione-legacy': _metadata(
        'passione-legacy',
        'github_release:tadelv/passione@v0.1.0',
      ),
      'passione-nightly': _metadata(
        'passione-nightly',
        'github_release:tadelv/passione@nightly',
      ),
    });
    _writeRemoteBundledRegistry(root, [
      'passione',
      'passione-legacy',
      'passione-nightly',
    ]);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('passione-nightly');
    final detachedFiles = {
      'passione-legacy': _snapshot(Directory('${root.path}/passione-legacy')),
      'passione-nightly': _snapshot(Directory('${root.path}/passione-nightly')),
    };

    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    expect(_readMetadata(root).keys.toList(), ['passione']);
    expect(_readRemoteBundledRegistry(root), ['passione']);
    for (final skinId in detachedFiles.keys) {
      expect(
        _snapshot(Directory('${root.path}/$skinId')),
        detachedFiles[skinId],
      );
      expect(storage.getSkin(skinId)!.reaMetadata, isNull);
      expect(storage.getSkin(skinId)!.isBundled, isFalse);
    }
    expect(settings.defaultSkinId, 'passione-nightly');
    expect(storage.defaultSkin!.id, 'passione-nightly');

    github.releases['tadelv/passione'] = _Release(
      tag: 'v0.10.0',
      id: 'passione',
      version: '0.10.0',
      html: 'passione-10',
    );
    final report = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(
      report.singleWhere((result) => result.item == 'tadelv/passione').status,
      RemoteUpdateStatus.updated,
    );
    expect(storage.getSkin('passione')!.version, '0.10.0');
    expect(
      _skinFile(root, 'passione', 'index.html'),
      '<html>passione-10</html>',
    );
    for (final skinId in detachedFiles.keys) {
      expect(
        _snapshot(Directory('${root.path}/$skinId')),
        detachedFiles[skinId],
      );
    }
  });

  test('an unconfigured source with two recorded skins is left alone at '
      'startup and still reported as ambiguous', () async {
    _installSkin(root, 'alpha');
    _installSkin(root, 'beta');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/unmanaged-skin@v1.0.0'),
      'beta': _metadata('beta', 'github_release:acme/unmanaged-skin@v1.0.0'),
    });
    final metadataBefore = _readMetadataFile(root);

    final storage = await openStorage();

    expect(_readMetadataFile(root), metadataBefore);
    expect(storage.getSkin('alpha')!.reaMetadata, isNotNull);
    expect(storage.getSkin('beta')!.reaMetadata, isNotNull);

    github.releases['acme/unmanaged-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
    );
    Object? error;
    await http.runWithClient(() async {
      try {
        await storage.updateAllSkins();
      } catch (e) {
        error = e;
      }
    }, () => github.client);

    expect(error, isA<RemoteUpdateException>());
    expect(
      (error! as RemoteUpdateException).failures.map(
        (failure) => remoteErrorReason(failure.error),
      ),
      {
        'GitHub release repository "acme/unmanaged-skin" is already the '
            'source of more than one installed skin ("alpha", "beta"), so an '
            'update cannot be matched to one skin. $_advice',
      },
    );
    expect(_readMetadataFile(root), metadataBefore);
  });

  test('a same-id installation from another repository is not detached and '
      'keeps updating from its own source', () async {
    configuredSources = [
      ..._configuredSources,
      {
        'type': 'github_release',
        'repo': 'tadelv/passione',
        'skinId': 'passione',
      },
    ];
    _installSkin(root, 'passione', version: '1.0.0');
    _writeMetadata(root, {
      'passione': _metadata(
        'passione',
        'github_release:acme/passione-fork@v1.0.0',
      ),
    });
    _writeRemoteBundledRegistry(root, []);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('passione');
    final passioneFiles = _snapshot(Directory('${root.path}/passione'));

    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    expect(
      _readMetadata(root)['passione']['sourceUrl'],
      'github_release:acme/passione-fork@v1.0.0',
    );
    expect(_readRemoteBundledRegistry(root), isEmpty);
    expect(_snapshot(Directory('${root.path}/passione')), passioneFiles);
    expect(storage.getSkin('passione')!.isBundled, isFalse);
    expect(settings.defaultSkinId, 'passione');

    github.releases['acme/passione-fork'] = _Release(
      tag: 'v2.0.0',
      id: 'passione',
      version: '2.0.0',
      html: 'fork-2',
    );
    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );

    expect(
      report.results.singleWhere((result) => result.item == 'passione').status,
      RemoteUpdateStatus.updated,
    );
    expect(storage.getSkin('passione')!.version, '2.0.0');
    expect(_skinFile(root, 'passione', 'index.html'), '<html>fork-2</html>');
    expect(
      _readMetadata(root)['passione']['sourceUrl'],
      'github_release:acme/passione-fork@v2.0.0',
    );
    expect(storage.getSkin('passione')!.isBundled, isFalse);
  });

  test('a same-tag release cache hit reports alreadyCurrent for a healthy '
      'package', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    final installed = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(installed.single.status, RemoteUpdateStatus.updated);
    expect(github.downloadCount, 1);

    final healthy = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(healthy.single.status, RemoteUpdateStatus.alreadyCurrent);
    expect(github.downloadCount, 1);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
  });

  test('a same-tag release cache hit repairs a missing or incomplete '
      'installed package', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    Future<RemoteUpdateStatus> check() async {
      final result = await http.runWithClient(
        () => storage.checkRemoteBundledSkins(),
        () => github.client,
      );
      return result.single.status;
    }

    Directory('${root.path}/alpha').deleteSync(recursive: true);
    expect(await check(), RemoteUpdateStatus.updated);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(github.downloadCount, 2);

    File('${root.path}/alpha/index.html').deleteSync();
    expect(await check(), RemoteUpdateStatus.updated);
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(github.downloadCount, 3);

    File('${root.path}/alpha/skin-manifest.json')
        .writeAsStringSync('{ not json');
    expect(await check(), RemoteUpdateStatus.updated);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(github.downloadCount, 4);

    File('${root.path}/alpha/skin-manifest.json').writeAsStringSync(
      jsonEncode({'id': 'beta', 'name': 'beta', 'version': '2.0.0'}),
    );
    expect(await check(), RemoteUpdateStatus.updated);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(storage.getSkin('beta'), isNull);
    expect(github.downloadCount, 5);
  });

  test('a same-tag release cache hit repairs an older restored copy of the '
      'package', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    _installSkin(root, 'alpha', version: '1.0.0');
    File('${root.path}/alpha/index.html')
        .writeAsStringSync('<html>alpha-1</html>');
    expect(
      File('${root.path}/alpha/skin-manifest.json').readAsStringSync(),
      contains('1.0.0'),
    );

    final repaired = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(repaired.single.status, RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
  });

  test('a same-tag release cache hit repairs an installed manifest that omits '
      'the bound skin id', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(github.downloadCount, 1);

    File('${root.path}/alpha/skin-manifest.json')
        .writeAsStringSync(jsonEncode({'name': 'alpha', 'version': '2.0.0'}));

    final repaired = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(repaired.single.status, RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(
      jsonDecode(_skinFile(root, 'alpha', 'skin-manifest.json'))['id'],
      'alpha',
    );
  });

  test('a same-tag release cache hit re-downloads a legacy record that has no '
      'recorded version and no readable manifest', () async {
    _installSkin(root, 'alpha', version: '2.0.0');
    File('${root.path}/alpha/skin-manifest.json').deleteSync();
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v2.0.0'),
    });
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    final repaired = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(repaired.single.status, RemoteUpdateStatus.updated);
    expect(github.downloadCount, 1);
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(_readMetadata(root)['alpha']['installedVersion'], '2.0.0');
  });

  test('a same-tag release cache hit reports failed when the repair download '
      'fails', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    Directory('${root.path}/alpha').deleteSync(recursive: true);
    github.downloadFailures[_assetUrl(
          'acme/release-skin',
          'v2.0.0',
          'skin.zip',
        )] =
        500;

    final failed = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(failed.single.status, RemoteUpdateStatus.failed);
    expect(failed.single.error, isA<RemoteServiceException>());
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    expect(github.downloadCount, 2);
  });

  test('a same-ETag branch cache hit verifies the installed package before '
      'reporting alreadyCurrent', () async {
    configuredSources = [
      {'type': 'github_branch', 'repo': 'acme/branch-skin', 'branch': 'dist'},
    ];
    github.branches['acme/branch-skin@dist'] = _Branch(id: 'branch-skin');
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    Future<RemoteUpdateStatus> check() async {
      final result = await http.runWithClient(
        () => storage.checkRemoteBundledSkins(),
        () => github.client,
      );
      return result.single.status;
    }

    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 1);
    expect(await check(), RemoteUpdateStatus.alreadyCurrent);
    expect(github.downloadCount, 1);

    File('${root.path}/branch-skin/index.html').deleteSync();
    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(_skinFile(root, 'branch-skin', 'index.html'), '<html>skin</html>');
  });

  test('a same-ETag branch cache hit repairs an installed manifest that omits '
      'the bound skin id', () async {
    configuredSources = [
      {'type': 'github_branch', 'repo': 'acme/branch-skin', 'branch': 'dist'},
    ];
    github.branches['acme/branch-skin@dist'] = _Branch(id: 'branch-skin');
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    Future<RemoteUpdateStatus> check() async {
      final result = await http.runWithClient(
        () => storage.checkRemoteBundledSkins(),
        () => github.client,
      );
      return result.single.status;
    }

    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 1);

    File('${root.path}/branch-skin/skin-manifest.json').writeAsStringSync(
      jsonEncode({'name': 'branch-skin', 'version': '1.0.0'}),
    );

    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(
      jsonDecode(_skinFile(root, 'branch-skin', 'skin-manifest.json'))['id'],
      'branch-skin',
    );
  });

  test('a same-ETag url cache hit verifies the installed package before '
      'reporting alreadyCurrent', () async {
    const url = 'https://skins.example.com/etag-skin.zip';
    configuredSources = [
      {'type': 'url', 'url': url},
    ];
    github.urls[url] = _UrlAsset(id: 'etag-skin', etag: 'url-etag-1');
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    Future<RemoteUpdateStatus> check() async {
      final result = await http.runWithClient(
        () => storage.checkRemoteBundledSkins(),
        () => github.client,
      );
      return result.single.status;
    }

    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 1);
    expect(await check(), RemoteUpdateStatus.alreadyCurrent);
    expect(github.downloadCount, 1);

    Directory('${root.path}/etag-skin').deleteSync(recursive: true);
    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(_skinFile(root, 'etag-skin', 'index.html'), '<html>skin</html>');
  });

  test('a same-Last-Modified url cache hit verifies the installed package '
      'before reporting alreadyCurrent', () async {
    const url = 'https://skins.example.com/example-skin.zip';
    configuredSources = [
      {'type': 'url', 'url': url},
    ];
    github.urls[url] = _UrlAsset(
      id: 'example-skin',
      lastModified: 'Wed, 01 Jan 2026 00:00:00 GMT',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    Future<RemoteUpdateStatus> check() async {
      final result = await http.runWithClient(
        () => storage.checkRemoteBundledSkins(),
        () => github.client,
      );
      return result.single.status;
    }

    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 1);
    expect(await check(), RemoteUpdateStatus.alreadyCurrent);
    expect(github.downloadCount, 1);

    Directory('${root.path}/example-skin').deleteSync(recursive: true);
    expect(await check(), RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(_skinFile(root, 'example-skin', 'index.html'), '<html>skin</html>');
  });

  test('the public skin JSON omits the recorded installed version while the '
      'stored record keeps it', () {
    final metadata = WebUIReaMetadata(
      skinId: 'alpha',
      sourceUrl: 'github_release:acme/release-skin@v2.0.0',
      commitHash: 'v2.0.0',
      installedVersion: '2.0.0',
      installedAt: DateTime.utc(2026, 1, 1),
      lastChecked: DateTime.utc(2026, 1, 2),
    );
    final skin = WebUISkin(
      id: 'alpha',
      name: 'alpha',
      path: '${root.path}/alpha',
      reaMetadata: metadata,
    );

    final publicMetadata = skin.toJson()['reaMetadata'] as Map<String, dynamic>;
    expect(
      publicMetadata.containsKey('installedVersion'),
      isFalse,
      reason: 'the public skin JSON must not expose the recorded version',
    );
    expect(jsonEncode(skin.toJson()), isNot(contains('installedVersion')));
    expect(publicMetadata['sourceUrl'], metadata.sourceUrl);
    expect(
      publicMetadata['lastChecked'],
      metadata.lastChecked!.toIso8601String(),
    );

    final stored = jsonDecode(
      jsonEncode(metadata.toStorageJson()),
    ) as Map<String, dynamic>;
    expect(stored['installedVersion'], '2.0.0');
    expect(WebUIReaMetadata.fromStorageJson(stored).installedVersion, '2.0.0');
    expect(WebUIReaMetadata.fromJson(stored).installedVersion, isNull);
    expect(
      WebUIReaMetadata.fromStorageJson(stored).sourceUrl,
      metadata.sourceUrl,
    );
  });

  test('a restarted storage verifies the recorded installed version and '
      'repairs a corrupted package', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(github.downloadCount, 1);
    expect(_readMetadata(root)['alpha']['installedVersion'], '2.0.0');

    final restarted = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await restarted.initialize(downloadRemote: false);
    expect(restarted.getSkin('alpha')!.reaMetadata!.installedVersion, '2.0.0');

    final healthy = await http.runWithClient(
      () => restarted.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(healthy.single.status, RemoteUpdateStatus.alreadyCurrent);
    expect(github.downloadCount, 1);
    expect(
      (restarted.getSkin('alpha')!.toJson()['reaMetadata']
              as Map<String, dynamic>)
          .containsKey('installedVersion'),
      isFalse,
    );

    File('${root.path}/alpha/index.html').deleteSync();
    final repaired = await http.runWithClient(
      () => restarted.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(repaired.single.status, RemoteUpdateStatus.updated);
    expect(github.downloadCount, 2);
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(_readMetadata(root)['alpha']['installedVersion'], '2.0.0');
    expect(
      jsonEncode(restarted.getSkin('alpha')!.toJson()),
      isNot(contains('installedVersion')),
    );
  });

  test('the REST skin payload omits the recorded installed version', () async {
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(_readMetadata(root)['alpha']['installedVersion'], '2.0.0');

    final list = storage.installedSkins.map((skin) => skin.toJson()).toList();
    final listed = list.singleWhere((skin) => skin['id'] == 'alpha');
    final listedMetadata = listed['reaMetadata'] as Map<String, dynamic>;
    expect(
      listedMetadata['sourceUrl'],
      'github_release:acme/release-skin@v2.0.0',
    );
    expect(listedMetadata.containsKey('installedVersion'), isFalse);
    expect(jsonEncode(list), isNot(contains('installedVersion')));

    final detail = storage.getSkin('alpha')!.toJson();
    expect(detail, listed);
    expect(jsonEncode(detail), isNot(contains('installedVersion')));
  });
}
