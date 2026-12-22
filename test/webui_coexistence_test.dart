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
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import 'helpers/mock_settings_service.dart';

const _sourcesAsset = 'skin_sources.json';
const _bundledManifestAsset = 'assets/bundled_skins/manifest.json';

Uint8List _skinZip({
  required String id,
  String version = '1.0.0',
  String? root,
  String html = 'skin',
  bool includeManifest = true,
}) {
  final directory = root ?? id;
  final archive = Archive();
  if (includeManifest) {
    archive.addFile(
      ArchiveFile.string(
        '$directory/skin-manifest.json',
        jsonEncode({'id': id, 'name': id, 'version': version}),
      ),
    );
  }
  archive.addFile(
    ArchiveFile.string('$directory/index.html', '<html>$html</html>'),
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _Release {
  _Release({
    required this.tag,
    required this.id,
    this.version = '1.0.0',
    this.html = 'skin',
    this.includeManifest = true,
  });

  final String tag;
  final String id;
  final String version;
  final String html;
  final bool includeManifest;
  String get assetName => 'skin.zip';
}

class _Branch {
  _Branch({required this.id, this.etag = 'branch-etag-1'});

  String id;
  String etag;
}

class _UrlAsset {
  _UrlAsset({required this.id, this.etag});

  String id;
  String? etag;
}

class _GitHub {
  final Map<String, _Release> releases = {};
  final Map<String, _Branch> branches = {};
  final Map<String, _UrlAsset> urls = {};
  final List<String> requests = [];
  final Map<String, Completer<void>> downloadGates = {};
  final Map<String, void Function()> downloadStartHooks = {};
  final Map<String, int> downloadFailures = {};
  int downloadCount = 0;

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
      final headers = {if (direct.etag != null) 'etag': direct.etag!};
      if (request.method == 'HEAD') {
        return http.Response('', 200, headers: headers);
      }
      await _awaitDownload(url);
      final failure = downloadFailures[url];
      if (failure != null) return http.Response('failed', failure);
      return http.Response.bytes(
        _skinZip(id: direct.id),
        200,
        headers: headers,
      );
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
            {
              'name': release.assetName,
              'browser_download_url':
                  'https://github.com/$repo/releases/download/${release.tag}/'
                  '${release.assetName}',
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
      if (release == null || asset.group(4) != release.assetName) {
        return http.Response('not found', 404);
      }
      await _awaitDownload(url);
      final failure = downloadFailures[url];
      if (failure != null) return http.Response('failed', failure);
      return http.Response.bytes(
        _skinZip(
          id: release.id,
          version: release.version,
          html: release.html,
          includeManifest: release.includeManifest,
        ),
        200,
      );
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
      return http.Response.bytes(
        _skinZip(id: branch.id),
        200,
        headers: {'etag': branch.etag},
      );
    }

    return http.Response('not found: $url', 404);
  }

  static String _repoKey(String owner, String repo) =>
      '${owner.toLowerCase()}/${repo.toLowerCase()}';
}

class _CoexistenceStorage extends WebUIStorage {
  _CoexistenceStorage(super.settingsController, {super.webUIDir});

  @override
  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() async =>
      const [];
}

class _RollbackFailureStorage extends WebUIStorage {
  _RollbackFailureStorage(super.settingsController, {super.webUIDir});

  bool failCandidatePublication = true;

  @override
  Future<void> moveSkinDirectory(
    Directory source,
    Directory destination,
  ) async {
    if (failCandidatePublication &&
        p.basename(source.path).startsWith('candidate_')) {
      failCandidatePublication = false;
      throw const FileSystemException('staged skin publication failed');
    }
    await super.moveSkinDirectory(source, destination);
  }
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
  String? directory,
  String version = '1.0.0',
  String? html,
}) {
  final skinDirectory = Directory('${root.path}/${directory ?? id}')
    ..createSync(recursive: true);
  File(
    '${skinDirectory.path}/skin-manifest.json',
  ).writeAsStringSync(jsonEncode({'id': id, 'name': id, 'version': version}));
  File('${skinDirectory.path}/index.html')
      .writeAsStringSync('<html>${html ?? id}</html>');
}

Map<String, dynamic> _readMetadata(Directory root) =>
    jsonDecode(File('${root.path}/.rea_metadata.json').readAsStringSync())
        as Map<String, dynamic>;

List<WebUISkin> _skinsForManifest(WebUIStorage storage, String manifestId) =>
    storage.installedSkins
        .where((skin) => skin.manifestId == manifestId)
        .toList();

Future<Object?> _capture(Future<void> Function() action) =>
    action().then<Object?>((_) => null, onError: (Object error) => error);

Future<Object?> _adoptRelease(
  WebUIStorage storage,
  String repo,
  String adoptInstallationId,
) async {
  try {
    await Function.apply(
      storage.installFromGitHubRelease,
      [repo],
      {#adoptInstallationId: adoptInstallationId},
    );
    return null;
  } catch (error) {
    return error;
  }
}

String _assetUrl(String repo, String tag, String asset) =>
    'https://github.com/$repo/releases/download/$tag/$asset';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;
  late Directory tempRoot;
  late Directory root;
  late _GitHub github;
  late List<Map<String, dynamic>> configuredSources;
  late List<String> bundledAssetSkinIds;
  late Map<String, Uint8List> bundledAssetArchives;

  Future<WebUIStorage> openStorage({
    SettingsController? settings,
    bool userOnly = true,
  }) async {
    final storage = userOnly
        ? _CoexistenceStorage(
            settings ?? SettingsController(MockSettingsService()),
            webUIDir: root,
          )
        : WebUIStorage(
            settings ?? SettingsController(MockSettingsService()),
            webUIDir: root,
          );
    await storage.initialize(downloadRemote: false);
    return storage;
  }

  setUp(() {
    tmpRoot = Directory.systemTemp.createTempSync('decaid_skin_coexist');
    tempRoot = Directory('${tmpRoot.path}/tmp')..createSync();
    root = Directory('${tmpRoot.path}/web-ui')..createSync(recursive: true);
    github = _GitHub();
    configuredSources = [];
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
    if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
  });

  test('first remote installs of the same manifest in clean roots use stable '
      'source-qualified ids', () async {
    Future<WebUIStorage> openIn(Directory directory) async {
      final storage = _CoexistenceStorage(
        SettingsController(MockSettingsService()),
        webUIDir: directory,
      );
      await storage.initialize(downloadRemote: false);
      return storage;
    }

    final rootA = Directory('${tmpRoot.path}/root-a')..createSync();
    final rootB = Directory('${tmpRoot.path}/root-b')..createSync();
    final rootC = Directory('${tmpRoot.path}/root-c')..createSync();
    final storageA = await openIn(rootA);
    final storageB = await openIn(rootB);
    final storageC = await openIn(rootC);
    github.releases['acme/fork-a'] = _Release(
      tag: 'v1.0.0',
      id: 'shared',
      version: '1.0.0',
      html: 'a-1',
    );
    github.releases['acme/fork-b'] = _Release(
      tag: 'v1.0.0',
      id: 'shared',
      version: '1.0.0',
      html: 'b-1',
    );

    await http.runWithClient(() async {
      await storageA.installFromGitHubRelease('acme/fork-a');
      await storageB.installFromGitHubRelease('acme/fork-b');
      await storageC.installFromGitHubRelease('acme/fork-a');
    }, () => github.client);

    final a = storageA.installedSkins.single;
    final b = storageB.installedSkins.single;
    final c = storageC.installedSkins.single;
    expect(a.manifestId, 'shared');
    expect(b.manifestId, 'shared');
    expect(a.id, isNot('shared'));
    expect(b.id, isNot('shared'));
    expect(a.id, startsWith('shared--'));
    expect(b.id, startsWith('shared--'));
    expect(a.id, isNot(b.id));
    expect(c.id, a.id, reason: 'the same source and manifest keep a stable id');
    expect(Directory('${rootA.path}/shared').existsSync(), isFalse);
    expect(Directory('${rootB.path}/shared').existsSync(), isFalse);

    github.releases['acme/fork-a'] = _Release(
      tag: 'v2.0.0',
      id: 'shared',
      version: '2.0.0',
      html: 'a-2',
    );
    await http.runWithClient(
      () => storageA.installFromGitHubRelease('acme/fork-a'),
      () => github.client,
    );
    expect(storageA.installedSkins.single.id, a.id);
    expect(storageA.getSkin(a.id)!.version, '2.0.0');
  });

  test('a local import gets an independent local identity without overwriting '
      'another local copy', () async {
    final storage = await openStorage();
    final firstZip = File('${root.path}/first-local.zip')
      ..writeAsBytesSync(
        _skinZip(id: 'local-skin', version: '1.0.0', html: 'local-1'),
      );
    final secondZip = File('${root.path}/second-local.zip')
      ..writeAsBytesSync(
        _skinZip(id: 'local-skin', version: '2.0.0', html: 'local-2'),
      );

    final firstId = await storage.installFromPath(firstZip.path);

    expect(firstId, isNot('local-skin'));
    expect(firstId, startsWith('local-skin--local-'));
    expect(Directory('${root.path}/local-skin').existsSync(), isFalse);
    expect(storage.getSkin(firstId)!.manifestId, 'local-skin');
    final firstFiles = _snapshot(Directory('${root.path}/$firstId'));

    final secondId = await storage.installFromPath(secondZip.path);

    expect(secondId, isNot('local-skin'));
    expect(secondId, isNot(firstId));
    expect(storage.getSkin(firstId)!.version, '1.0.0');
    expect(_snapshot(Directory('${root.path}/$firstId')), firstFiles);
    expect(storage.getSkin(secondId)!.version, '2.0.0');
    expect(storage.getSkin(secondId)!.manifestId, 'local-skin');
    final restarted = await openStorage();
    expect(restarted.getSkin(firstId)!.manifestId, 'local-skin');
    expect(restarted.getSkin(secondId)!.manifestId, 'local-skin');
  });

  test(
    'a local import leaves an existing unprotected local package intact',
    () async {
      _installSkin(root, 'legacy-local', version: '0.1.0', html: 'legacy');
      final storage = await openStorage();
      final legacyFiles = _snapshot(Directory('${root.path}/legacy-local'));
      final localZip = File('${root.path}/local-fork.zip')
        ..writeAsBytesSync(
          _skinZip(id: 'legacy-local', version: '2.0.0', html: 'local-2'),
        );

      final installedId = await storage.installFromPath(localZip.path);

      expect(installedId, isNot('legacy-local'));
      expect(installedId, startsWith('legacy-local--local-'));
      expect(_snapshot(Directory('${root.path}/legacy-local')), legacyFiles);
      expect(storage.getSkin('legacy-local')!.version, '0.1.0');
      expect(storage.getSkin(installedId)!.version, '2.0.0');
      expect(storage.getSkin(installedId)!.manifestId, 'legacy-local');
    },
  );

  test('local imports of the same manifest in clean roots keep independent '
      'local ids', () async {
    Future<WebUIStorage> openIn(Directory directory) async {
      final storage = _CoexistenceStorage(
        SettingsController(MockSettingsService()),
        webUIDir: directory,
      );
      await storage.initialize(downloadRemote: false);
      return storage;
    }

    final rootA = Directory('${tmpRoot.path}/local-root-a')..createSync();
    final rootB = Directory('${tmpRoot.path}/local-root-b')..createSync();
    final zipPath = '${tmpRoot.path}/local-shared.zip';
    File(zipPath).writeAsBytesSync(_skinZip(id: 'local-shared'));
    final storageA = await openIn(rootA);
    final storageB = await openIn(rootB);

    final idA = await storageA.installFromPath(zipPath);
    final idB = await storageB.installFromPath(zipPath);

    expect(idA, isNot('local-shared'));
    expect(idB, isNot('local-shared'));
    expect(idA, isNot(idB));
    expect(storageA.getSkin(idA)!.manifestId, 'local-shared');
    expect(storageB.getSkin(idB)!.manifestId, 'local-shared');
  });

  test('a genuinely asset-bundled original and a same-id fork coexist through '
      'selection, update, restart and removal', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    final settings = SettingsController(MockSettingsService());
    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    expect(storage.installedSkins.map((skin) => skin.id), ['asset-skin']);
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
    await storage.setDefaultSkin('asset-skin');
    final assetFiles = _snapshot(Directory('${root.path}/asset-skin'));

    github.releases['acme/fork-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'asset-skin',
      version: '1.0.0',
      html: 'fork-1',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/fork-skin'),
      () => github.client,
    );

    final copies = _skinsForManifest(storage, 'asset-skin');
    expect(copies, hasLength(2));
    final original = storage.getSkin('asset-skin')!;
    expect(original.isBundled, isTrue);
    expect(original.manifestId, 'asset-skin');
    expect(settings.defaultSkinId, 'asset-skin');
    expect(storage.defaultSkin!.id, 'asset-skin');
    final fork = copies.singleWhere((skin) => skin.id != 'asset-skin');
    expect(fork.id, isNot('asset-skin'));
    expect(fork.manifestId, 'asset-skin');
    expect(fork.isBundled, isFalse);
    expect(fork.reaMetadata!.sourceUrl, contains('acme/fork-skin'));
    expect(fork.version, '1.0.0');
    expect(_snapshot(Directory('${root.path}/asset-skin')), assetFiles);
    expect(
      _readMetadata(root).containsKey('asset-skin'),
      isFalse,
      reason: 'the fork does not add provenance to the asset original',
    );
    expect(_readMetadata(root)[fork.id]['manifestId'], 'asset-skin');
    expect(
      _readMetadata(root)[fork.id]['sourceUrl'],
      contains('acme/fork-skin'),
    );
    expect(() => storage.removeSkin('asset-skin'), throwsA(isA<Exception>()));

    await storage.setDefaultSkin(fork.id);
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'asset-skin',
      version: '2.0.0',
      html: 'fork-2',
    );
    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );
    final forkResult = report.results.singleWhere(
      (result) => result.item == fork.id,
    );
    expect(forkResult.status, RemoteUpdateStatus.updated);
    expect(storage.getSkin(fork.id)!.version, '2.0.0');
    expect(
      File('${root.path}/${fork.id}/index.html').readAsStringSync(),
      '<html>fork-2</html>',
    );
    expect(_snapshot(Directory('${root.path}/asset-skin')), assetFiles);
    expect(storage.getSkin('asset-skin')!.version, '0.9.0');
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);

    final restarted = WebUIStorage(settings, webUIDir: root);
    await restarted.initialize(downloadRemote: false);
    expect(restarted.getSkin('asset-skin')!.path, original.path);
    expect(restarted.getSkin('asset-skin')!.isBundled, isTrue);
    expect(restarted.getSkin(fork.id)!.path, fork.path);
    expect(restarted.getSkin(fork.id)!.manifestId, 'asset-skin');
    expect(restarted.defaultSkin!.id, fork.id);
    expect(_snapshot(Directory('${root.path}/asset-skin')), assetFiles);

    await restarted.removeSkin(fork.id);
    expect(restarted.getSkin(fork.id), isNull);
    expect(Directory('${root.path}/${fork.id}').existsSync(), isFalse);
    expect(restarted.getSkin('asset-skin')!.isBundled, isTrue);
    expect(settings.defaultSkinId, 'asset-skin');
    expect(_snapshot(Directory('${root.path}/asset-skin')), assetFiles);
    await expectLater(
      restarted.removeSkin('asset-skin'),
      throwsA(isA<Exception>()),
    );
  });

  test('a remotely bundled original and a same-id fork keep independent '
      'updates, provenance and protection', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/release-skin',
        'skinId': 'alpha',
      },
    ];
    final settings = SettingsController(MockSettingsService());
    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'original-1',
    );
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    await storage.setDefaultSkin('alpha');
    final originalFiles = _snapshot(Directory('${root.path}/alpha'));
    final originalMetadata =
        _readMetadata(root)['alpha'] as Map<String, dynamic>;
    expect(storage.getSkin('alpha')!.isBundled, isTrue);

    github.releases['acme/fork-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'fork-1',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/fork-skin'),
      () => github.client,
    );
    final fork = _skinsForManifest(
      storage,
      'alpha',
    ).singleWhere((skin) => skin.id != 'alpha');
    expect(fork.manifestId, 'alpha');
    expect(fork.isBundled, isFalse);
    expect(fork.reaMetadata!.sourceUrl, contains('acme/fork-skin'));
    expect(settings.defaultSkinId, 'alpha');
    expect(_snapshot(Directory('${root.path}/alpha')), originalFiles);
    expect(_readMetadata(root)['alpha'], originalMetadata);
    expect(_readMetadata(root)['alpha']['manifestId'], 'alpha');

    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    final forkReport = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );
    expect(
      forkReport.results.singleWhere((result) => result.item == fork.id).status,
      RemoteUpdateStatus.updated,
    );
    expect(storage.getSkin(fork.id)!.version, '2.0.0');
    expect(_snapshot(Directory('${root.path}/alpha')), originalFiles);
    expect(storage.getSkin('alpha')!.version, '1.0.0');

    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'original-2',
    );
    final originalReport = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(originalReport.single.status, RemoteUpdateStatus.updated);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>original-2</html>',
    );
    expect(storage.getSkin(fork.id)!.version, '2.0.0');
    expect(
      _readMetadata(root)['alpha']['sourceUrl'],
      'github_release:acme/release-skin@v2.0.0',
    );
    expect(storage.getSkin('alpha')!.isBundled, isTrue);
    await expectLater(storage.removeSkin('alpha'), throwsA(isA<Exception>()));

    await storage.setDefaultSkin(fork.id);
    final restarted = WebUIStorage(settings, webUIDir: root);
    await restarted.initialize(downloadRemote: false);
    expect(restarted.getSkin('alpha')!.isBundled, isTrue);
    expect(restarted.getSkin(fork.id)!.manifestId, 'alpha');
    expect(restarted.defaultSkin!.id, fork.id);
    await restarted.removeSkin(fork.id);
    expect(restarted.getSkin('alpha')!.isBundled, isTrue);
    expect(settings.defaultSkinId, 'alpha');
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>original-2</html>',
    );
  });

  test('source aliases and case-distinct branches create one installation per '
      'normalized source', () async {
    final storage = await openStorage();
    github.branches['acme/multi@dist'] = _Branch(id: 'alpha', etag: 'dist-1');
    github.branches['acme/multi@Dist'] = _Branch(id: 'alpha', etag: 'Dist-1');
    github.releases['acme/multi'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'release-1',
    );
    github.branches['acme/multi@fork'] = _Branch(id: 'alpha');

    await http.runWithClient(() async {
      await storage.installFromGitHub('acme/multi', branch: 'dist');
      await storage.installFromGitHub('Acme/Multi', branch: 'dist');
    }, () => github.client);
    final distCopy = storage.installedSkins.singleWhere(
      (skin) => skin.reaMetadata?.sourceUrl == 'github_branch:acme/multi@dist',
    );
    expect(_skinsForManifest(storage, 'alpha'), hasLength(1));
    expect(distCopy.id, isNot('alpha'));
    expect(distCopy.id, startsWith('alpha--'));

    github.branches['acme/multi@dist'] = _Branch(id: 'alpha', etag: 'dist-2');
    await http.runWithClient(
      () => storage.installFromGitHub('ACME/MULTI', branch: 'dist'),
      () => github.client,
    );
    expect(storage.installedSkins, hasLength(1));
    expect(
      storage.getSkin(distCopy.id)!.reaMetadata!.sourceUrl!.toLowerCase(),
      'github_branch:acme/multi@dist',
    );

    await http.runWithClient(() async {
      await storage.installFromGitHub('acme/multi', branch: 'Dist');
      await storage.installFromGitHubRelease('acme/multi');
      await storage.installFromGitHub('acme/multi', branch: 'fork');
    }, () => github.client);

    final copies = _skinsForManifest(storage, 'alpha');
    expect(copies, hasLength(4));
    expect(copies.map((skin) => skin.id).toSet(), hasLength(4));
    expect(
      copies.where((skin) => skin.isBundled),
      isEmpty,
      reason: 'an unconfigured source is removable',
    );
    final branchDist = copies.singleWhere(
      (skin) => skin.reaMetadata?.sourceUrl == 'github_branch:acme/multi@Dist',
    );
    final branchFork = copies.singleWhere(
      (skin) => skin.reaMetadata?.sourceUrl == 'github_branch:acme/multi@fork',
    );
    final release = copies.singleWhere(
      (skin) =>
          skin.reaMetadata?.sourceUrl == 'github_release:acme/multi@v1.0.0',
    );
    expect(branchDist.id, isNot(branchFork.id));
    expect(branchDist.id, isNot(release.id));
    expect(branchFork.id, isNot(release.id));
    for (final copy in copies) {
      expect(copy.manifestId, 'alpha');
      expect(
        File('${root.path}/${copy.id}/skin-manifest.json').readAsStringSync(),
        contains('"id":"alpha"'),
      );
    }
  });

  test('a different manifest id from an associated source is rejected without '
      'changing the installation', () async {
    final storage = await openStorage();
    github.releases['acme/one-skin'] = _Release(tag: 'v1.0.0', id: 'alpha');
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/one-skin'),
      () => github.client,
    );
    final installed = storage.installedSkins.single;
    final files = _snapshot(Directory(installed.path));
    final metadataBefore = File('${root.path}/.rea_metadata.json')
        .readAsStringSync();
    github.releases['acme/one-skin'] = _Release(tag: 'v2.0.0', id: 'beta');

    final error = await _capture(
      () => http.runWithClient(
        () => storage.installFromGitHubRelease('acme/one-skin'),
        () => github.client,
      ),
    );

    expect(error, isA<Exception>());
    expect(error.toString(), contains('beta'));
    expect(_skinsForManifest(storage, 'beta'), isEmpty);
    expect(_skinsForManifest(storage, 'alpha'), hasLength(1));
    expect(storage.getSkin(installed.id)!.id, installed.id);
    expect(_snapshot(Directory(installed.path)), files);
    expect(
      File('${root.path}/.rea_metadata.json').readAsStringSync(),
      metadataBefore,
    );
  });

  test('a normal remote install creates a fork instead of silently adopting a '
      'same-id local installation', () async {
    _installSkin(root, 'alpha', version: '0.5.0', html: 'local-alpha');
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    final storage = await openStorage(settings: settings);
    final localFiles = _snapshot(Directory('${root.path}/alpha'));

    github.releases['acme/unrelated-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'remote-alpha',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/unrelated-skin'),
      () => github.client,
    );

    final local = storage.getSkin('alpha')!;
    expect(local.version, '0.5.0');
    expect(local.reaMetadata, isNull);
    expect(_snapshot(Directory('${root.path}/alpha')), localFiles);
    expect(settings.defaultSkinId, 'alpha');
    final remote = _skinsForManifest(
      storage,
      'alpha',
    ).singleWhere((skin) => skin.id != 'alpha');
    expect(remote.version, '1.0.0');
    expect(remote.manifestId, 'alpha');
    expect(remote.reaMetadata!.sourceUrl, contains('acme/unrelated-skin'));
    expect(remote.isBundled, isFalse);
    expect(
      File('${root.path}/.rea_metadata.json').readAsStringSync(),
      isNot(contains('"skinId":"alpha"')),
    );
  });

  test('explicit adoption retains the target installation id, selection and '
      'subsequent updates', () async {
    _installSkin(root, 'orphan', version: '0.3.0', html: 'orphan-local');
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('orphan');
    final storage = await openStorage(settings: settings);
    final originalPath = storage.getSkin('orphan')!.path;
    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'orphan',
      version: '1.0.0',
      html: 'adopted-1',
    );

    final error = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/adopt-skin', 'orphan'),
      () => github.client,
    );

    expect(error, isNull);
    expect(storage.installedSkins.map((skin) => skin.id), ['orphan']);
    final adopted = storage.getSkin('orphan')!;
    expect(adopted.id, 'orphan');
    expect(adopted.manifestId, 'orphan');
    expect(adopted.path, originalPath);
    expect(adopted.version, '1.0.0');
    expect(
      adopted.reaMetadata!.sourceUrl,
      'github_release:acme/adopt-skin@v1.0.0',
    );
    expect(adopted.reaMetadata!.manifestId, 'orphan');
    expect(settings.defaultSkinId, 'orphan');
    expect(storage.defaultSkin!.id, 'orphan');

    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'orphan',
      version: '2.0.0',
      html: 'adopted-2',
    );
    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );
    expect(report.results.single.status, RemoteUpdateStatus.updated);
    expect(storage.getSkin('orphan')!.version, '2.0.0');
    expect(storage.getSkin('orphan')!.path, originalPath);
    expect(settings.defaultSkinId, 'orphan');
  });

  test('an adopted installation repairs a missing directory at its adopted id '
      'and rejects a changed declaration', () async {
    _installSkin(root, 'orphan', version: '0.3.0', html: 'orphan-local');
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('orphan');
    final storage = await openStorage(settings: settings);
    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'orphan',
      version: '1.0.0',
      html: 'adopted-1',
    );
    final adoptError = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/adopt-skin', 'orphan'),
      () => github.client,
    );
    expect(adoptError, isNull);

    Directory('${root.path}/orphan').deleteSync(recursive: true);
    final restarted = await openStorage(settings: settings);
    expect(restarted.getSkin('orphan'), isNull);
    final metadataBefore = File('${root.path}/.rea_metadata.json')
        .readAsStringSync();

    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'different',
      version: '2.0.0',
      html: 'changed-2',
    );
    Object? mismatch;
    await http.runWithClient(() async {
      try {
        await restarted.installFromGitHubRelease('acme/adopt-skin');
      } catch (error) {
        mismatch = error;
      }
    }, () => github.client);
    expect(mismatch, isA<Exception>());
    expect(
      File('${root.path}/.rea_metadata.json').readAsStringSync(),
      metadataBefore,
    );
    expect(Directory('${root.path}/orphan').existsSync(), isFalse);
    expect(restarted.installedSkins, isEmpty);

    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'orphan',
      version: '3.0.0',
      html: 'adopted-3',
    );
    await http.runWithClient(
      () => restarted.installFromGitHubRelease('acme/adopt-skin'),
      () => github.client,
    );
    expect(
      restarted.getSkin('orphan')?.path,
      Directory('${root.path}/orphan').path,
    );
    expect(restarted.getSkin('orphan')!.manifestId, 'orphan');
    expect(restarted.getSkin('orphan')!.version, '3.0.0');
    expect(
      _readMetadata(root)['orphan']['sourceUrl'],
      'github_release:acme/adopt-skin@v3.0.0',
    );
    expect(settings.defaultSkinId, 'orphan');

    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v4.0.0',
      id: 'orphan',
      version: '4.0.0',
      html: 'adopted-4',
    );
    final report = await http.runWithClient(
      () => restarted.checkForSkinUpdates(),
      () => github.client,
    );
    final result = report.results.single;
    expect(result.item, 'orphan');
    expect(result.id, 'orphan');
    expect(result.status, RemoteUpdateStatus.updated);
    expect(restarted.getSkin('orphan')!.version, '4.0.0');
  });

  test('failed, mismatched and already-claimed adoptions preserve local files '
      'and metadata', () async {
    _installSkin(root, 'orphan', version: '0.3.0', html: 'orphan-local');
    _installSkin(root, 'claimed', version: '0.4.0', html: 'claimed-local');
    _installSkin(root, 'other', version: '0.5.0', html: 'other-remote');
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('orphan');
    final storage = await openStorage(settings: settings);
    final orphanFiles = _snapshot(Directory('${root.path}/orphan'));
    final orphanManifest = File('${root.path}/orphan/skin-manifest.json')
        .readAsStringSync();

    github.releases['acme/adopt-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'orphan',
      version: '1.0.0',
      html: 'adopted-1',
    );
    github.downloadFailures[_assetUrl(
          'acme/adopt-skin',
          'v1.0.0',
          'skin.zip',
        )] =
        500;
    final failure = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/adopt-skin', 'orphan'),
      () => github.client,
    );
    expect(failure, isA<Exception>());
    expect(_snapshot(Directory('${root.path}/orphan')), orphanFiles);
    expect(
      File('${root.path}/orphan/skin-manifest.json').readAsStringSync(),
      orphanManifest,
    );
    expect(storage.getSkin('orphan')!.reaMetadata, isNull);
    expect(settings.defaultSkinId, 'orphan');
    expect(File('${root.path}/.rea_metadata.json').existsSync(), isFalse);

    github.downloadFailures.clear();
    github.releases['acme/wrong-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'different',
      version: '1.0.0',
    );
    final mismatch = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/wrong-skin', 'orphan'),
      () => github.client,
    );
    expect(mismatch, isA<Exception>());
    expect(_snapshot(Directory('${root.path}/orphan')), orphanFiles);
    expect(storage.getSkin('orphan')!.reaMetadata, isNull);

    github.releases['acme/owner-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'other',
      version: '1.0.0',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/owner-skin'),
      () => github.client,
    );
    final otherId = _skinsForManifest(storage, 'other')
        .singleWhere(
          (skin) =>
              skin.reaMetadata?.sourceUrl?.contains('acme/owner-skin') ?? false,
        )
        .id;
    github.releases['acme/owner-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'orphan',
      version: '2.0.0',
    );
    final claimed = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/owner-skin', 'orphan'),
      () => github.client,
    );
    expect(claimed, isA<Exception>());
    expect(_snapshot(Directory('${root.path}/orphan')), orphanFiles);
    expect(storage.getSkin('orphan')!.reaMetadata, isNull);
    expect(storage.getSkin(otherId)!.version, '1.0.0');

    final missing = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/adopt-skin', 'absent-id'),
      () => github.client,
    );
    expect(missing, isA<Exception>());
    expect(_snapshot(Directory('${root.path}/orphan')), orphanFiles);
    expect(settings.defaultSkinId, 'orphan');
  });

  test('adoption rejects a package that declares no manifest id and keeps '
      'the local installation unchanged', () async {
    _installSkin(root, 'orphan', version: '0.3.0', html: 'orphan-local');
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('orphan');
    final storage = await openStorage(settings: settings);
    final orphanFiles = _snapshot(Directory('${root.path}/orphan'));
    final orphanManifest = File('${root.path}/orphan/skin-manifest.json')
        .readAsStringSync();

    github.releases['acme/undeclared-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'orphan',
      version: '1.0.0',
      html: 'undeclared-1',
      includeManifest: false,
    );
    final error = await http.runWithClient(
      () => _adoptRelease(storage, 'acme/undeclared-skin', 'orphan'),
      () => github.client,
    );

    expect(error, isA<Exception>());
    expect(_snapshot(Directory('${root.path}/orphan')), orphanFiles);
    expect(
      File('${root.path}/orphan/skin-manifest.json').readAsStringSync(),
      orphanManifest,
    );
    expect(storage.getSkin('orphan')!.reaMetadata, isNull);
    expect(settings.defaultSkinId, 'orphan');
    expect(File('${root.path}/.rea_metadata.json').existsSync(), isFalse);
  });

  test(
    'competing adoptions from two sources allow exactly one owner',
    () async {
      _installSkin(root, 'orphan', version: '0.3.0', html: 'orphan-local');
      final settings = SettingsController(MockSettingsService());
      await settings.setDefaultSkinId('orphan');
      final storage = await openStorage(settings: settings);
      github.releases['acme/adopt-a'] = _Release(
        tag: 'v1.0.0',
        id: 'orphan',
        version: '1.0.0',
        html: 'a-1',
      );
      github.releases['acme/adopt-b'] = _Release(
        tag: 'v1.0.0',
        id: 'orphan',
        version: '2.0.0',
        html: 'b-1',
      );
      final aStarted = Completer<void>();
      final aGate = Completer<void>();
      final aUrl = _assetUrl('acme/adopt-a', 'v1.0.0', 'skin.zip');
      github.downloadStartHooks[aUrl] = () {
        if (!aStarted.isCompleted) aStarted.complete();
      };
      github.downloadGates[aUrl] = aGate;

      await http.runWithClient(() async {
        final first = _adoptRelease(storage, 'acme/adopt-a', 'orphan');
        await aStarted.future;
        final secondError = await _adoptRelease(
          storage,
          'acme/adopt-b',
          'orphan',
        );
        expect(secondError, isNull);
        aGate.complete();
        final firstError = await first;
        expect(firstError, isA<Exception>());
      }, () => github.client);

      expect(storage.installedSkins.map((skin) => skin.id), ['orphan']);
      final owner = storage.getSkin('orphan')!;
      expect(owner.manifestId, 'orphan');
      expect(owner.reaMetadata!.sourceUrl, contains('acme/adopt-b'));
      expect(
        File('${root.path}/orphan/index.html').readAsStringSync(),
        '<html>b-1</html>',
      );
      expect(settings.defaultSkinId, 'orphan');
    },
  );

  test('concurrent same-id installs from two sources create independent copies '
      'without overwriting one another', () async {
    final storage = await openStorage();
    const firstUrl = 'https://skins.example.com/shared-a.zip';
    const secondUrl = 'https://skins.example.com/shared-b.zip';
    github.urls[firstUrl] = _UrlAsset(id: 'shared', etag: 'a-1');
    github.urls[secondUrl] = _UrlAsset(id: 'shared', etag: 'b-1');
    final firstStarted = Completer<void>();
    final firstGate = Completer<void>();
    github.downloadStartHooks[firstUrl] = () {
      if (!firstStarted.isCompleted) firstStarted.complete();
    };
    github.downloadGates[firstUrl] = firstGate;

    await http.runWithClient(() async {
      final first = storage.installFromUrl(firstUrl);
      await firstStarted.future;
      await storage.installFromUrl(secondUrl);
      firstGate.complete();
      await first;
    }, () => github.client);

    final copies = _skinsForManifest(storage, 'shared');
    expect(copies, hasLength(2));
    expect(copies.map((skin) => skin.id).toSet(), hasLength(2));
    final firstCopy = copies.singleWhere(
      (skin) => skin.reaMetadata?.sourceUrl == firstUrl,
    );
    final secondCopy = copies.singleWhere(
      (skin) => skin.reaMetadata?.sourceUrl == secondUrl,
    );
    expect(
      File('${root.path}/${firstCopy.id}/index.html').readAsStringSync(),
      '<html>skin</html>',
    );
    expect(
      File('${root.path}/${secondCopy.id}/index.html').readAsStringSync(),
      '<html>skin</html>',
    );
    expect(_readMetadata(root)[firstCopy.id]['sourceUrl'], firstUrl);
    expect(_readMetadata(root)[secondCopy.id]['sourceUrl'], secondUrl);
    expect(firstCopy.manifestId, 'shared');
    expect(secondCopy.manifestId, 'shared');
  });

  test(
    'a stale update does not resurrect a concurrently removed fork',
    () async {
      final settings = SettingsController(MockSettingsService());
      final storage = await openStorage(settings: settings);
      github.releases['acme/fork-skin'] = _Release(
        tag: 'v1.0.0',
        id: 'alpha',
        version: '1.0.0',
        html: 'fork-1',
      );
      await http.runWithClient(
        () => storage.installFromGitHubRelease('acme/fork-skin'),
        () => github.client,
      );
      final fork = _skinsForManifest(storage, 'alpha').single;
      expect(storage.getSkin(fork.id), isNotNull);

      github.releases['acme/fork-skin'] = _Release(
        tag: 'v2.0.0',
        id: 'alpha',
        version: '2.0.0',
        html: 'fork-2',
      );
      final updateStarted = Completer<void>();
      final updateGate = Completer<void>();
      final updateUrl = _assetUrl('acme/fork-skin', 'v2.0.0', 'skin.zip');
      github.downloadStartHooks[updateUrl] = () {
        if (!updateStarted.isCompleted) updateStarted.complete();
      };
      github.downloadGates[updateUrl] = updateGate;

      await http.runWithClient(() async {
        final update = _capture(
          () => storage.installFromGitHubRelease('acme/fork-skin'),
        );
        await updateStarted.future;
        await storage.removeSkin(fork.id);
        updateGate.complete();
        final error = await update;
        expect(error, isA<Exception>());
      }, () => github.client);

      expect(storage.getSkin(fork.id), isNull);
      expect(Directory('${root.path}/${fork.id}').existsSync(), isFalse);
      final metadataFile = File('${root.path}/.rea_metadata.json');
      if (metadataFile.existsSync()) {
        expect(_readMetadata(root).containsKey(fork.id), isFalse);
      }
      final restarted = await openStorage(settings: settings);
      expect(restarted.getSkin(fork.id), isNull);
    },
  );

  test('retired installation ids are not reused by another source while the '
      'same source can restore its identity', () async {
    _installSkin(root, 'shared', html: 'legacy-shared');
    File('${root.path}/.rea_metadata.json').writeAsStringSync(
      jsonEncode({
        'shared': {
          'skinId': 'shared',
          'manifestId': 'shared',
          'sourceUrl': 'github_release:acme/first-skin@v1.0.0',
          'installedAt': '2026-01-01T00:00:00.000',
        },
      }),
    );
    final storage = await openStorage();
    expect(storage.getSkin('shared'), isNotNull);
    await storage.removeSkin('shared');
    expect(storage.getSkin('shared'), isNull);

    github.releases['acme/second-skin'] = _Release(tag: 'v1.0.0', id: 'shared');
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/second-skin'),
      () => github.client,
    );
    final second = _skinsForManifest(storage, 'shared').single;
    expect(second.id, isNot('shared'));
    expect(second.manifestId, 'shared');
    expect(second.reaMetadata!.sourceUrl, contains('acme/second-skin'));
    expect(
      () => storage.setDefaultSkin('shared'),
      throwsA(isA<Exception>()),
      reason: 'a removed historical id must not resolve to another fork',
    );

    github.releases['acme/first-skin'] = _Release(tag: 'v2.0.0', id: 'shared');
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/first-skin'),
      () => github.client,
    );
    final restored = _skinsForManifest(
      storage,
      'shared',
    ).singleWhere((skin) => skin.reaMetadata!.sourceUrl!.contains('first'));
    expect(restored.id, 'shared');
    expect(restored.manifestId, 'shared');
    expect(
      _skinsForManifest(storage, 'shared').map((skin) => skin.id).toSet(),
      hasLength(2),
    );
    final restarted = await openStorage();
    expect(restarted.getSkin('shared')!.manifestId, 'shared');
    expect(restarted.getSkin(second.id)!.manifestId, 'shared');
  });

  test('existing historical installations keep ids, files and selection while '
      'new forks use qualified ids across restart', () async {
    _installSkin(root, 'alpha', version: '0.9.0', html: 'legacy-alpha');
    File('${root.path}/.rea_metadata.json').writeAsStringSync(
      jsonEncode({
        'alpha': {
          'skinId': 'alpha',
          'sourceUrl': 'github_release:acme/legacy-skin@v0.9.0',
          'installedAt': '2026-01-01T00:00:00.000',
          'lastChecked': '2026-01-02T00:00:00.000',
        },
      }),
    );
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    final storage = await openStorage(settings: settings);
    expect(
      storage.getSkin('alpha')!.path,
      Directory('${root.path}/alpha').path,
    );
    expect(storage.getSkin('alpha')!.manifestId, 'alpha');
    expect(settings.defaultSkinId, 'alpha');

    github.releases['acme/fork-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'fork-1',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/fork-skin'),
      () => github.client,
    );
    final fork = _skinsForManifest(
      storage,
      'alpha',
    ).singleWhere((skin) => skin.id != 'alpha');
    expect(fork.manifestId, 'alpha');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/legacy-skin@v0.9.0',
    );
    expect(storage.getSkin('alpha')!.reaMetadata!.manifestId, 'alpha');
    expect(settings.defaultSkinId, 'alpha');

    final restarted = await openStorage(settings: settings);
    expect(restarted.getSkin('alpha')!.path, storage.getSkin('alpha')!.path);
    expect(restarted.getSkin(fork.id)!.path, fork.path);
    expect(restarted.getSkin(fork.id)!.manifestId, 'alpha');
    expect(restarted.defaultSkin!.id, 'alpha');
    expect(
      File('${root.path}/alpha/skin-manifest.json').readAsStringSync(),
      contains('0.9.0'),
    );
  });

  test('a fork with a matching cached validator repairs missing files without '
      'touching the original', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/release-skin',
        'skinId': 'alpha',
      },
    ];
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'original-1',
    );
    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    final originalFiles = _snapshot(Directory('${root.path}/alpha'));

    const forkUrl = 'https://skins.example.com/fork.zip';
    github.urls[forkUrl] = _UrlAsset(id: 'alpha', etag: 'fork-etag-1');
    await http.runWithClient(
      () => storage.installFromUrl(forkUrl),
      () => github.client,
    );
    final fork = _skinsForManifest(
      storage,
      'alpha',
    ).singleWhere((skin) => skin.id != 'alpha');
    expect(_readMetadata(root)[fork.id]['etag'], 'fork-etag-1');

    File('${root.path}/${fork.id}/index.html').deleteSync();
    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );
    final result = report.results.singleWhere((item) => item.item == fork.id);
    expect(result.status, RemoteUpdateStatus.updated);
    expect(File('${root.path}/${fork.id}/index.html').existsSync(), isTrue);
    expect(_readMetadata(root)[fork.id]['etag'], 'fork-etag-1');
    expect(_readMetadata(root)[fork.id]['manifestId'], 'alpha');
    expect(_snapshot(Directory('${root.path}/alpha')), originalFiles);
    expect(storage.getSkin('alpha')!.isBundled, isTrue);
  });

  test('an interrupted fork update rolls back the fork without changing the '
      'original provenance', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/release-skin',
        'skinId': 'alpha',
      },
    ];
    final originalStorage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await originalStorage.initialize(downloadRemote: false);
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'original-1',
    );
    await http.runWithClient(
      () => originalStorage.checkRemoteBundledSkins(),
      () => github.client,
    );
    final originalFiles = _snapshot(Directory('${root.path}/alpha'));

    github.releases['acme/fork-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'fork-1',
    );
    await http.runWithClient(
      () => originalStorage.installFromGitHubRelease('acme/fork-skin'),
      () => github.client,
    );
    final fork = _skinsForManifest(
      originalStorage,
      'alpha',
    ).singleWhere((skin) => skin.id != 'alpha');
    final forkFiles = _snapshot(Directory('${root.path}/${fork.id}'));
    final forkMetadataBefore = jsonEncode(_readMetadata(root)[fork.id]);
    final originalMetadataBefore = jsonEncode(_readMetadata(root)['alpha']);

    final failing = _RollbackFailureStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await failing.initialize(downloadRemote: false);
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    await http.runWithClient(() async {
      await expectLater(
        failing.installFromGitHubRelease('acme/fork-skin'),
        throwsA(isA<FileSystemException>()),
      );
      expect(_snapshot(Directory('${root.path}/${fork.id}')), forkFiles);
    }, () => github.client);

    final persisted = _readMetadata(root);
    expect(jsonEncode(persisted[fork.id]), forkMetadataBefore);
    expect(jsonEncode(persisted['alpha']), originalMetadataBefore);
    expect(_snapshot(Directory('${root.path}/alpha')), originalFiles);
    final restarted = await openStorage();
    expect(restarted.getSkin(fork.id)!.version, '1.0.0');
    expect(restarted.getSkin(fork.id)!.manifestId, 'alpha');
    expect(restarted.getSkin('alpha')!.version, '1.0.0');
  });
}
