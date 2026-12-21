import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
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

void _seedArchivePackage(Directory root, String skinId, Uint8List bytes) {
  final prefix = '$skinId/';
  for (final entry in ZipDecoder().decodeBytes(bytes).files) {
    if (!entry.isFile) continue;
    final relative = entry.name.startsWith(prefix)
        ? entry.name.substring(prefix.length)
        : entry.name;
    final file = File(p.joinAll([root.path, skinId, ...relative.split('/')]));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(entry.content as List<int>);
  }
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

class _GatedCommitStorage extends WebUIStorage {
  _GatedCommitStorage(super.settingsController, {super.webUIDir});

  final commitStarted = Completer<void>();
  final commitGate = Completer<void>();
  final commitPublished = Completer<void>();
  final contenderQueued = Completer<void>();
  String? _marker;
  bool _gateOnCopy = false;
  bool _gateOnMove = false;
  bool _gateAfterMove = false;
  bool _paused = false;
  bool _pausedAfterMove = false;

  void gateOnCopyOf(String marker) {
    _marker = marker;
    _gateOnCopy = true;
  }

  void gateOnMoveOf(String marker) {
    _marker = marker;
    _gateOnMove = true;
  }

  void gateAfterMoveOf(String marker) {
    _marker = marker;
    _gateAfterMove = true;
  }

  void observeContenderQueued({String skinId = 'alpha'}) {
    skinDestinationQueueObserver = (queuedSkinId, queued) {
      if (queuedSkinId == skinId && queued) _completeOnce(contenderQueued);
    };
  }

  Future<void> _pauseAtDestinationCommit(String path) async {
    final marker = _marker;
    if (_paused || marker == null) return;
    final index = File(p.join(path, 'index.html'));
    if (!index.existsSync()) return;
    if (!index.readAsStringSync().contains(marker)) return;
    _paused = true;
    _completeOnce(commitStarted);
    await commitGate.future;
  }

  Future<void> _pauseAfterDestinationCommit(String path) async {
    final marker = _marker;
    if (_pausedAfterMove || marker == null) return;
    final index = File(p.join(path, 'index.html'));
    if (!index.existsSync()) return;
    if (!index.readAsStringSync().contains(marker)) return;
    _pausedAfterMove = true;
    _completeOnce(commitPublished);
    await commitGate.future;
  }

  @override
  Future<void> copySkinFiles(Directory source, Directory destination) async {
    if (_gateOnCopy) await _pauseAtDestinationCommit(source.path);
    await super.copySkinFiles(source, destination);
  }

  @override
  Future<void> moveSkinDirectory(
    Directory source,
    Directory destination,
  ) async {
    if (_gateOnMove) await _pauseAtDestinationCommit(source.path);
    await super.moveSkinDirectory(source, destination);
    if (_gateAfterMove) await _pauseAfterDestinationCommit(destination.path);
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

Map<String, String> _contents(Directory directory) {
  final entries = <String, String>{};
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File) continue;
    entries[p.relative(entity.path, from: directory.path)] = base64Encode(
      entity.readAsBytesSync(),
    );
  }
  return entries;
}

void _replaceWithIdenticalContents(Directory directory) {
  final files = {
    for (final entity in directory.listSync(recursive: true))
      if (entity is File)
        p.relative(entity.path, from: directory.path): entity.readAsBytesSync(),
  };
  directory.deleteSync(recursive: true);
  directory.createSync(recursive: true);
  for (final entry in files.entries) {
    final file = File(p.joinAll([directory.path, ...entry.key.split('/')]));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(entry.value);
  }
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

String _finalInstallationState(Directory root, String skinId) {
  String readOrMissing(String path) {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : '<missing>';
  }

  final skinDirectory = '${root.path}/$skinId';
  final metadataFile = File('${root.path}/.rea_metadata.json');
  final metadata = metadataFile.existsSync()
      ? _readMetadata(root)[skinId] as Map<String, dynamic>?
      : null;
  final recordedIds = metadataFile.existsSync()
      ? (_readMetadata(root).keys.toList()..sort()).join(',')
      : '<missing>';
  return 'files:${readOrMissing('$skinDirectory/index.html')}'
      '|manifest:${readOrMissing('$skinDirectory/skin-manifest.json')}'
      '|provenance:${metadata?['sourceUrl'] ?? '<none>'}'
      '|records:$recordedIds';
}

String _assetUrl(String repo, String tag, String asset) =>
    'https://github.com/$repo/releases/download/$tag/$asset';

String _archiveUrl(String repo, String branch) =>
    'https://github.com/$repo/archive/refs/heads/$branch.zip';

void _completeOnce(Completer<void> completer) {
  if (!completer.isCompleted) completer.complete();
}

Matcher _crossSourceConflict({
  required String skinId,
  String? existingSource,
  String? incomingSource,
}) => isA<UserFacingFormatException>().having(
  (error) => error.message,
  'message',
  allOf([
    contains(skinId),
    if (existingSource != null) contains(existingSource),
    if (incomingSource != null) contains(incomingSource),
  ]),
);

Future<Object?> _captureInstallError(Future<void> install) =>
    install.then<Object?>((_) => null, onError: (Object error) => error);

bool _reportsCrossSourceConflict(
  Object? error, {
  required String skinId,
  String? existingSource,
  String? incomingSource,
}) {
  if (error == null) return false;
  final message = error is UserFacingException
      ? error.message
      : error.toString();
  return message.contains(skinId) &&
      (existingSource == null || message.contains(existingSource)) &&
      (incomingSource == null || message.contains(incomingSource));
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
    'a failed manual recovery of a migration-detached legacy skin keeps its '
    'files and proof across restarts, and a successful one clears it',
    () async {
      _installSkin(root, 'beta', version: '0.2.2');
      _writeMetadata(root, {
        'beta': _metadata(
          'beta',
          'github_release:acme/release-skin@nova-v0.2.2',
        ),
      });
      _writeRemoteBundledRegistry(root, ['beta']);
      final settings = SettingsController(MockSettingsService());
      await settings.setDefaultSkinId('beta');
      final storage = await openStorage(settings: settings);

      final betaFiles = _snapshot(Directory('${root.path}/beta'));
      expect(
        storage.getSkin('beta')!.reaMetadata,
        isNull,
        reason: 'the startup migration detached the legacy binding',
      );
      expect(_readRemoteBundledRegistry(root), isEmpty);
      expect(storage.getSkin('beta')!.isBundled, isFalse);
      expect(_readMetadata(root), isEmpty);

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
      expect(_readMetadata(root), isEmpty);
      expect(_readRemoteBundledRegistry(root), isEmpty);
      final proofFile = File('${root.path}/.detached_recovery.json');
      final proof = proofFile.readAsStringSync();
      expect(
        proof,
        contains('beta'),
        reason: 'a failed recovery keeps the eligibility of the installation',
      );

      final restarted = await openStorage(settings: settings);
      expect(restarted.getSkin('beta')!.reaMetadata, isNull);
      expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
      expect(
        proofFile.readAsStringSync(),
        proof,
        reason: 'the failed recovery keeps its proof across a restart',
      );

      github.downloadFailures.remove(failingUrl);
      await http.runWithClient(
        () => restarted.installFromGitHubRelease('acme/nova-skin'),
        () => github.client,
      );

      expect(restarted.getSkin('beta')!.version, '3.0.0');
      expect(_skinFile(root, 'beta', 'index.html'), '<html>beta-3</html>');
      expect(
        _readMetadata(root)['beta']['sourceUrl'],
        'github_release:acme/nova-skin@v3.0.0',
      );
      expect(_readRemoteBundledRegistry(root), isEmpty);
      expect(restarted.getSkin('beta')!.isBundled, isFalse);
      expect(settings.defaultSkinId, 'beta');
      expect(
        proofFile.existsSync(),
        isFalse,
        reason: 'the successful recovery clears the recorded eligibility',
      );

      github.releases['acme/nova-skin'] = _Release(
        tag: 'v4.0.0',
        id: 'beta',
        version: '4.0.0',
        html: 'beta-4',
      );
      final report = await http.runWithClient(
        () => restarted.checkForSkinUpdates(),
        () => github.client,
      );
      final advanced = report.results.singleWhere((r) => r.item == 'beta');
      expect(advanced.status, RemoteUpdateStatus.updated);
      expect(restarted.getSkin('beta')!.version, '4.0.0');
      expect(_skinFile(root, 'beta', 'index.html'), '<html>beta-4</html>');

      await restarted.removeSkin('beta');
      expect(Directory('${root.path}/beta').existsSync(), isFalse);
      expect(
        File('${root.path}/.detached_recovery.json').existsSync(),
        isFalse,
        reason: 'the recovery proof is cleared once the skin is removed',
      );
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

  test('a stale recorded source that startup does not detach still rejects a '
      'same-id install from another source', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/legacy-nova-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final storage = await openStorage();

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
    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/nova-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'beta',
            existingSource: 'acme/legacy-nova-skin',
            incomingSource: 'acme/nova-skin',
          ),
        ),
        reason:
            'a recorded source that the startup migration did not detach is '
            'not replaced because its stale bundled marker is set',
      ),
      () => github.client,
    );

    expect(_snapshot(Directory('${root.path}/beta')), betaFiles);
    expect(_readMetadataFile(root), metadataBefore);
    expect(_readRemoteBundledRegistry(root), registryBefore);
    expect(storage.getSkin('beta')!.isBundled, isTrue);
    expect(storage.getSkin('beta')!.reaMetadata, isNotNull);
    await expectLater(storage.removeSkin('beta'), throwsA(isA<Exception>()));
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
        'decentespresso/passione': 'passione',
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
            .singleWhere((entry) => entry['repo'] == 'decentespresso/passione');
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
    expect(
      _readMetadata(root)['passione']['sourceUrl'],
      'github_release:decentespresso/passione@v0.9.7',
    );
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

    github.releases['decentespresso/passione'] = _Release(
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
      report
          .singleWhere((result) => result.item == 'decentespresso/passione')
          .status,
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
        'repo': 'decentespresso/passione',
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

  test('a same-id cross-source fork is rejected while a remotely bundled '
      'original keeps its files, source, selection and protection', () async {
    final settings = SettingsController(MockSettingsService());
    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'alpha-1',
    );

    await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    await storage.setDefaultSkin('alpha');

    expect(
      storage.getSkin('alpha')!.isBundled,
      isTrue,
      reason: 'the configured release installs the remotely bundled original',
    );
    expect(_readRemoteBundledRegistry(root), ['alpha']);
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);
    final registryBefore = _readRemoteBundledRegistry(root);

    github.releases['acme/fork-skin'] = _Release(
      tag: 'v9.0.0',
      id: 'alpha',
      version: '9.0.0',
      html: 'fork-9',
    );
    github.branches['acme/release-skin@fork'] = _Branch(id: 'alpha');

    await http.runWithClient(() async {
      await expectLater(
        storage.installFromGitHubRelease('acme/fork-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'acme/release-skin',
            incomingSource: 'acme/fork-skin',
          ),
        ),
        reason:
            'a same-id fork release from another repository is rejected '
            'with a conflict naming the manifest id and both sources',
      );
      await expectLater(
        storage.installFromGitHub('acme/release-skin', branch: 'fork'),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'acme/release-skin',
            incomingSource: 'fork',
          ),
        ),
        reason:
            'a same-id fork branch of one repository is a different '
            'distribution source and is rejected with a conflict',
      );
    }, () => github.client);

    expect(
      _snapshot(Directory('${root.path}/alpha')),
      alphaFiles,
      reason: 'the rejected fork installs leave the original files intact',
    );
    expect(
      _readMetadataFile(root),
      metadataBefore,
      reason:
          'the rejected fork installs leave the original source metadata '
          'unchanged',
    );
    expect(
      _readRemoteBundledRegistry(root),
      registryBefore,
      reason: 'the rejected fork installs leave the bundled registry unchanged',
    );
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.defaultSkin?.id, 'alpha');
    expect(
      storage.getSkin('alpha')!.isBundled,
      isTrue,
      reason: 'the original keeps its bundled protection after the rejection',
    );
    await expectLater(
      storage.removeSkin('alpha'),
      throwsA(isA<Exception>()),
      reason: 'the remotely bundled original stays removal protected',
    );
  });

  test('a same-id cross-source fork is rejected while a genuinely '
      'asset-bundled original keeps its files and protection', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>asset-0.9</html>',
      reason: 'startup installs the original from the bundled asset archive',
    );
    final assetFiles = _snapshot(Directory('${root.path}/asset-skin'));
    expect(
      storage.getSkin('asset-skin')!.isBundled,
      isTrue,
      reason:
          'the archive installed from the bundled assets is classified as '
          'bundled without a seeded remote marker',
    );
    await expectLater(
      storage.removeSkin('asset-skin'),
      throwsA(isA<Exception>()),
      reason: 'the asset-bundled original is removal protected',
    );
    github.releases['acme/asset-fork'] = _Release(
      tag: 'v1.0.0',
      id: 'asset-skin',
      version: '1.0.0',
      html: 'asset-fork-1',
    );

    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/asset-fork'),
        throwsA(
          _crossSourceConflict(
            skinId: 'asset-skin',
            incomingSource: 'acme/asset-fork',
          ),
        ),
        reason:
            'a same-id fork is rejected instead of replacing the '
            'original that startup installed from the bundled asset archive',
      ),
      () => github.client,
    );

    expect(
      _snapshot(Directory('${root.path}/asset-skin')),
      assetFiles,
      reason: 'the rejected fork install leaves the asset-bundled files intact',
    );
    expect(
      storage.getSkin('asset-skin')!.reaMetadata,
      isNull,
      reason: 'the asset-bundled original is not adopted by the fork source',
    );
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
  });

  test('an older genuine asset-seeded package without a provenance record '
      'keeps its bundled protection', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    final first = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await first.initialize(downloadRemote: false);
    final assetFiles = _snapshot(Directory('${root.path}/asset-skin'));
    File('${root.path}/.bundled_asset_registry.json').deleteSync();

    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    expect(
      _snapshot(Directory('${root.path}/asset-skin')),
      assetFiles,
      reason: 'the existing package is not reseeded or modified',
    );
    expect(
      storage.getSkin('asset-skin')!.isBundled,
      isTrue,
      reason:
          'the installed package still matches the bundled asset archive '
          'without a recorded provenance entry',
    );
    await expectLater(
      storage.removeSkin('asset-skin'),
      throwsA(isA<Exception>()),
      reason: 'an older asset-installed package stays removal protected',
    );

    github.releases['acme/asset-fork'] = _Release(
      tag: 'v1.0.0',
      id: 'asset-skin',
      version: '1.0.0',
      html: 'asset-fork-1',
    );
    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/asset-fork'),
        throwsA(
          _crossSourceConflict(
            skinId: 'asset-skin',
            incomingSource: 'acme/asset-fork',
          ),
        ),
        reason: 'the verified asset copy still rejects another source',
      ),
      () => github.client,
    );
    expect(_snapshot(Directory('${root.path}/asset-skin')), assetFiles);
  });

  test('startup asset seeding keeps a selected local installation that '
      'declares the bundled skin id in another directory', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      html: 'canonical',
    );
    _installSkin(root, 'asset-skin', directory: 'local-asset-skin');
    final localFiles = _snapshot(Directory('${root.path}/local-asset-skin'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('asset-skin');

    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    expect(
      Directory('${root.path}/asset-skin').existsSync(),
      isFalse,
      reason:
          'startup does not add a canonical copy of an id that another local '
          'directory already provides',
    );
    expect(_snapshot(Directory('${root.path}/local-asset-skin')), localFiles);
    expect(p.basename(storage.defaultSkin!.path), 'local-asset-skin');
    expect(settings.defaultSkinId, 'asset-skin');
    expect(
      storage.getSkin('asset-skin')!.isBundled,
      isFalse,
      reason: 'the selected local installation is not claimed as bundled',
    );
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('asset-skin')),
      reason: 'the skipped asset seed records no provenance',
    );
    expect(
      File('${root.path}/.rea_metadata.json').existsSync(),
      isFalse,
      reason: 'the local installation stays without a recorded source',
    );
    expect(tempRoot.listSync(), isEmpty);

    final restarted = WebUIStorage(settings, webUIDir: root);
    await restarted.initialize(downloadRemote: false);
    expect(Directory('${root.path}/asset-skin').existsSync(), isFalse);
    expect(_snapshot(Directory('${root.path}/local-asset-skin')), localFiles);
    expect(restarted.getSkin('asset-skin')!.isBundled, isFalse);

    await restarted.removeSkin('asset-skin');
    expect(Directory('${root.path}/local-asset-skin').existsSync(), isFalse);
  });

  test(
    'a tracked fork whose files match a bundled asset byte for byte stays '
    'removable, keeps its selection and updates from its own source',
    () async {
      configuredSources = [
        {
          'type': 'github_release',
          'repo': 'acme/asset-source',
          'skinId': 'asset-skin',
        },
      ];
      bundledAssetSkinIds = ['asset-skin'];
      bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
        id: 'asset-skin',
        version: '1.0.0',
        html: 'asset-skin',
      );
      _installSkin(root, 'asset-skin', version: '1.0.0');
      _writeMetadata(root, {
        'asset-skin': _metadata(
          'asset-skin',
          'github_release:acme/asset-fork@v1.0.0',
        ),
      });
      final settings = SettingsController(MockSettingsService());
      await settings.setDefaultSkinId('asset-skin');
      final metadataBefore = _readMetadataFile(root);

      final storage = WebUIStorage(settings, webUIDir: root);
      await storage.initialize(downloadRemote: false);

      expect(
        storage.getSkin('asset-skin')!.isBundled,
        isFalse,
        reason:
            'PROBE-VIOLATION tracked-fork-bundled: a recorded independent '
            'publisher wins over byte equality with the bundled asset archive',
      );
      expect(_readMetadataFile(root), metadataBefore);
      expect(settings.defaultSkinId, 'asset-skin');
      expect(storage.defaultSkin?.id, 'asset-skin');

      github.releases['acme/asset-fork'] = _Release(
        tag: 'v2.0.0',
        id: 'asset-skin',
        version: '2.0.0',
        html: 'fork-2',
      );
      final report = await http.runWithClient(
        () => storage.checkForSkinUpdates(),
        () => github.client,
      );
      final updated = report.results.singleWhere(
        (result) => result.item == 'asset-skin',
      );
      expect(
        updated.status,
        RemoteUpdateStatus.updated,
        reason: 'the tracked fork updates from its own source',
      );
      expect(storage.getSkin('asset-skin')!.version, '2.0.0');
      expect(
        _readMetadata(root)['asset-skin']['sourceUrl'],
        'github_release:acme/asset-fork@v2.0.0',
        reason: 'the tracked fork updates only its own tracking data',
      );
      expect(storage.getSkin('asset-skin')!.isBundled, isFalse);

      await storage.removeSkin('asset-skin');
      expect(Directory('${root.path}/asset-skin').existsSync(), isFalse);
    },
  );

  test('a recorded asset seed repairs missing files before its first remote '
      'update after restart', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
    );
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/asset-source',
        'skinId': 'asset-skin',
      },
    ];
    final settings = SettingsController(MockSettingsService());
    final seeded = WebUIStorage(settings, webUIDir: root);
    await seeded.initialize(downloadRemote: false);
    await seeded.setDefaultSkin('asset-skin');
    File('${root.path}/asset-skin/index.html').deleteSync();
    final restarted = WebUIStorage(settings, webUIDir: root);
    await restarted.initialize(downloadRemote: false);
    github.releases['acme/asset-source'] = _Release(
      tag: 'v2',
      id: 'asset-skin',
      html: 'repaired-seed',
    );
    final result = await http.runWithClient(
      restarted.checkRemoteBundledSkins,
      () => github.client,
    );
    expect(
      result.single.status,
      RemoteUpdateStatus.updated,
      reason: 'actual seed provenance permits canonical missing-file repair',
    );
    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>repaired-seed</html>',
    );
    expect(restarted.defaultSkin?.id, 'asset-skin');
    expect(restarted.getSkin('asset-skin')!.isBundled, isTrue);
  });

  test('the configured publisher of a genuine asset-seeded original updates '
      'and repairs it, and a fork stays rejected', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/asset-source',
        'skinId': 'asset-skin',
      },
    ];
    final settings = SettingsController(MockSettingsService());
    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    await storage.setDefaultSkin('asset-skin');

    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>asset-0.9</html>',
      reason: 'startup installs the original from the bundled asset archive',
    );
    expect(
      storage.getSkin('asset-skin')!.reaMetadata,
      isNull,
      reason: 'the seeded asset original has no recorded distribution source',
    );
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);

    github.releases['acme/asset-source'] = _Release(
      tag: 'v1.0.0',
      id: 'asset-skin',
      version: '1.0.0',
      html: 'canonical-1',
    );
    final updated = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(
      updated.single.status,
      RemoteUpdateStatus.updated,
      reason:
          'the configured publisher of the skin id installs over the package '
          'the app itself seeded from its bundled asset archive',
    );
    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>canonical-1</html>',
    );
    expect(
      _readMetadata(root)['asset-skin']['sourceUrl'],
      'github_release:acme/asset-source@v1.0.0',
      reason: 'the seeded original now records its canonical publisher',
    );
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
    await expectLater(
      storage.removeSkin('asset-skin'),
      throwsA(isA<Exception>()),
      reason: 'the updated asset skin keeps its removal protection',
    );

    github.releases['acme/asset-fork'] = _Release(
      tag: 'v9.0.0',
      id: 'asset-skin',
      version: '9.0.0',
      html: 'fork-9',
    );
    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/asset-fork'),
        throwsA(
          _crossSourceConflict(
            skinId: 'asset-skin',
            existingSource: 'acme/asset-source',
            incomingSource: 'acme/asset-fork',
          ),
        ),
        reason:
            'a fork of the same id is still rejected once the canonical '
            'publisher owns the installation',
      ),
      () => github.client,
    );
    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>canonical-1</html>',
    );

    File('${root.path}/asset-skin/index.html').deleteSync();
    final repaired = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(
      repaired.single.status,
      RemoteUpdateStatus.updated,
      reason: 'the same source repairs the missing file of its own package',
    );
    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>canonical-1</html>',
    );
    expect(settings.defaultSkinId, 'asset-skin');
    expect(storage.defaultSkin?.id, 'asset-skin');
  });

  test(
    'a fork that merely occupies a bundled asset id keeps its own identity '
    'while the canonical package conflicts instead of marking it bundled',
    () async {
      bundledAssetSkinIds = ['asset-skin'];
      bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
        id: 'asset-skin',
        version: '0.9.0',
        html: 'asset-0.9',
      );
      configuredSources = [
        {
          'type': 'github_release',
          'repo': 'acme/asset-source',
          'skinId': 'asset-skin',
        },
      ];
      _installSkin(root, 'asset-skin', version: '1.0.0');
      _writeRemoteBundledRegistry(root, []);
      final forkFiles = _snapshot(Directory('${root.path}/asset-skin'));
      github.releases['acme/asset-source'] = _Release(
        tag: 'v0.9.0',
        id: 'asset-skin',
        version: '0.9.0',
        html: 'canonical-0.9',
      );

      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: root,
      );
      await http.runWithClient(
        () => storage.initialize(downloadRemote: true),
        () => github.client,
      );

      expect(
        _snapshot(Directory('${root.path}/asset-skin')),
        forkFiles,
        reason:
            'the fork keeps its files because the bundled asset is only '
            'seeded into an empty destination',
      );
      expect(storage.getSkin('asset-skin')!.version, '1.0.0');
      expect(
        storage.getSkin('asset-skin')!.isBundled,
        isFalse,
        reason:
            'a directory the app did not seed is not claimed as '
            'asset-bundled from the assets manifest alone',
      );
      expect(storage.getSkin('asset-skin')!.reaMetadata, isNull);
      expect(_readRemoteBundledRegistry(root), isEmpty);
      expect(
        File('${root.path}/.bundled_asset_registry.json').existsSync(),
        isFalse,
        reason:
            'no asset provenance is recorded for a package the app did not '
            'install from its bundled assets',
      );

      await storage.removeSkin('asset-skin');
      expect(
        Directory('${root.path}/asset-skin').existsSync(),
        isFalse,
        reason: 'the local package that occupied the id stays removable',
      );
    },
  );

  test('an archive-name asset keeps a previously installed identical '
      'original bundled and removal protected at offline startup while its '
      'canonical publisher still updates it', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/streamline-release',
        'skinId': 'streamline.js',
      },
    ];
    bundledAssetSkinIds = ['streamline-js'];
    final archive = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = archive;
    _seedArchivePackage(root, 'streamline.js', archive);
    final installedFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('streamline.js')!.isBundled,
      isTrue,
      reason:
          'P2-ARCHIVE-STARTUP: the package that matches the bundled archive '
          'content is bundled at startup even though the archive is named '
          'after its repository instead of its manifest id',
    );
    expect(
      _snapshot(Directory('${root.path}/streamline.js')),
      installedFiles,
      reason: 'startup neither reseeds nor modifies the existing package',
    );
    expect(storage.installedSkins.map((skin) => skin.id), [
      'streamline.js',
    ], reason: 'the repository name of the archive is not a skin id');
    expect(
      Directory('${root.path}/streamline-js').existsSync(),
      isFalse,
      reason: 'no directory named after the repository is created',
    );
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(storage.defaultSkin!.path), 'streamline.js');
    await expectLater(
      storage.removeSkin('streamline.js'),
      throwsA(isA<Exception>()),
      reason: 'the bundled original stays removal protected',
    );

    github.releases['acme/streamline-release'] = _Release(
      tag: 'v1.0.0',
      id: 'streamline.js',
      version: '1.0.0',
      html: 'canonical-1',
    );
    final updated = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(
      updated.single.status,
      RemoteUpdateStatus.updated,
      reason:
          'the configured publisher of the skin id updates the package the '
          'app recognises as bundled from its repository-named archive',
    );
    expect(
      _skinFile(root, 'streamline.js', 'index.html'),
      '<html>canonical-1</html>',
    );
    expect(
      _readMetadata(root)['streamline.js']['sourceUrl'],
      'github_release:acme/streamline-release@v1.0.0',
    );
    expect(storage.getSkin('streamline.js')!.isBundled, isTrue);

    final canonicalFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final metadataBeforeFork = _readMetadataFile(root);
    github.releases['acme/streamline-fork'] = _Release(
      tag: 'v9.0.0',
      id: 'streamline.js',
      version: '9.0.0',
      html: 'fork-9',
    );
    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/streamline-fork'),
        throwsA(
          _crossSourceConflict(
            skinId: 'streamline.js',
            existingSource: 'acme/streamline-release',
            incomingSource: 'acme/streamline-fork',
          ),
        ),
        reason:
            'an independent same-id fork is rejected instead of replacing '
            'the bundled original',
      ),
      () => github.client,
    );
    expect(_snapshot(Directory('${root.path}/streamline.js')), canonicalFiles);
    expect(_readMetadataFile(root), metadataBeforeFork);
    expect(settings.defaultSkinId, 'streamline.js');
    expect(storage.getSkin('streamline.js')!.isBundled, isTrue);
    await expectLater(
      storage.removeSkin('streamline.js'),
      throwsA(isA<Exception>()),
      reason: 'the rejected fork leaves the removal protection in place',
    );

    final restarted = WebUIStorage(settings, webUIDir: root);
    await restarted.initialize(downloadRemote: false);

    expect(
      _snapshot(Directory('${root.path}/streamline.js')),
      canonicalFiles,
      reason: 'restart keeps the files the canonical publisher installed',
    );
    expect(
      restarted.getSkin('streamline.js')!.isBundled,
      isTrue,
      reason: 'restart keeps the bundled classification of the skin id',
    );
    expect(
      _readMetadata(root)['streamline.js']['sourceUrl'],
      'github_release:acme/streamline-release@v1.0.0',
      reason: 'restart keeps the recorded canonical publisher',
    );
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(restarted.defaultSkin!.path), 'streamline.js');
    expect(
      Directory('${root.path}/streamline-js').existsSync(),
      isFalse,
      reason: 'restart does not add a directory named after the repository',
    );
    await expectLater(
      restarted.removeSkin('streamline.js'),
      throwsA(isA<Exception>()),
      reason: 'restart keeps the bundled original removal protected',
    );
  });

  test('a mismatched archive-name asset does not adopt a modified local '
      'package that declares its id, and the canonical source cannot take it '
      'over', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/streamline-release',
        'skinId': 'streamline.js',
      },
    ];
    bundledAssetSkinIds = ['streamline-js'];
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    _installSkin(root, 'streamline.js', version: '0.9.0');
    final localFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('streamline.js')!.isBundled,
      isFalse,
      reason:
          'a local package whose content differs from the archive is not '
          'claimed as the bundled original',
    );
    expect(
      _snapshot(Directory('${root.path}/streamline.js')),
      localFiles,
      reason: 'the unverifiable local package is left untouched',
    );
    expect(storage.getSkin('streamline.js')!.reaMetadata, isNull);
    expect(settings.defaultSkinId, 'streamline.js');
    expect(
      Directory('${root.path}/streamline-js').existsSync(),
      isFalse,
      reason: 'no directory named after the repository is created',
    );
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('streamline.js')),
      reason: 'no asset provenance is recorded for the unverifiable copy',
    );

    github.releases['acme/streamline-release'] = _Release(
      tag: 'v1.0.0',
      id: 'streamline.js',
      version: '1.0.0',
      html: 'canonical-1',
    );
    final canonical = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(canonical.single.status, RemoteUpdateStatus.failed);
    expect(
      _reportsCrossSourceConflict(
        canonical.single.error,
        skinId: 'streamline.js',
        incomingSource: 'acme/streamline-release',
      ),
      isTrue,
      reason:
          'the canonical source reports a conflict instead of silently '
          'replacing the local package it cannot verify',
    );
    expect(_snapshot(Directory('${root.path}/streamline.js')), localFiles);
    expect(storage.getSkin('streamline.js')!.reaMetadata, isNull);

    await storage.removeSkin('streamline.js');
    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason: 'the local package stays removable',
    );
  });

  test('an independently tracked fork with identical archive-name asset '
      'bytes stays removable while the canonical package conflicts', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/streamline-release',
        'skinId': 'streamline.js',
      },
    ];
    bundledAssetSkinIds = ['streamline-js'];
    final archive = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = archive;
    _seedArchivePackage(root, 'streamline.js', archive);
    _writeMetadata(root, {
      'streamline.js': _metadata(
        'streamline.js',
        'github_release:acme/streamline-fork@v1.0.0',
      ),
    });
    final forkFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final metadataBefore = _readMetadataFile(root);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('streamline.js')!.isBundled,
      isFalse,
      reason:
          'an independently tracked publisher keeps precedence over byte '
          'equality with a repository-named asset archive',
    );
    expect(_snapshot(Directory('${root.path}/streamline.js')), forkFiles);
    expect(_readMetadataFile(root), metadataBefore);
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(storage.defaultSkin!.path), 'streamline.js');
    expect(
      Directory('${root.path}/streamline-js').existsSync(),
      isFalse,
      reason: 'no directory named after the repository is created',
    );

    github.releases['acme/streamline-release'] = _Release(
      tag: 'v0.9.0',
      id: 'streamline.js',
      version: '0.9.0',
      html: 'canonical-0.9',
    );
    github.releases['acme/streamline-fork'] = _Release(
      tag: 'v2.0.0',
      id: 'streamline.js',
      version: '2.0.0',
      html: 'fork-2',
    );
    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );

    final canonical = report.results.singleWhere(
      (result) => result.item == 'acme/streamline-release',
    );
    expect(canonical.status, RemoteUpdateStatus.failed);
    expect(
      _reportsCrossSourceConflict(
        canonical.error,
        skinId: 'streamline.js',
        existingSource: 'acme/streamline-fork',
        incomingSource: 'acme/streamline-release',
      ),
      isTrue,
      reason:
          'the canonical package reports the same-id fork instead of '
          'taking over its installation',
    );
    expect(
      report.results
          .singleWhere((result) => result.item == 'streamline.js')
          .status,
      RemoteUpdateStatus.updated,
      reason: 'the fork still updates from its own source',
    );
    expect(storage.getSkin('streamline.js')!.version, '2.0.0');
    expect(
      _skinFile(root, 'streamline.js', 'index.html'),
      '<html>fork-2</html>',
    );
    expect(
      _readMetadata(root)['streamline.js']['sourceUrl'],
      'github_release:acme/streamline-fork@v2.0.0',
    );
    expect(storage.getSkin('streamline.js')!.isBundled, isFalse);
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(storage.defaultSkin!.path), 'streamline.js');

    await storage.removeSkin('streamline.js');
    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason: 'the independently tracked fork stays removable',
    );
  });

  test('an archive-name asset whose stem differs from its declared id still '
      'protects the installed copy', () async {
    bundledAssetSkinIds = ['NSX'];
    final archive = _skinZip(
      id: 'NSX-skin',
      root: 'NSX-skin',
      version: '0.4.3',
      html: 'nsx-0.4.3',
    );
    bundledAssetArchives['assets/bundled_skins/NSX.zip'] = archive;
    _seedArchivePackage(root, 'NSX-skin', archive);
    final installedFiles = _snapshot(Directory('${root.path}/NSX-skin'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('NSX-skin');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('NSX-skin')!.isBundled,
      isTrue,
      reason:
          'P2-ARCHIVE-STARTUP: a declared id that differs from the archive '
          'stem is still bundled at startup',
    );
    expect(_snapshot(Directory('${root.path}/NSX-skin')), installedFiles);
    expect(settings.defaultSkinId, 'NSX-skin');
    expect(p.basename(storage.defaultSkin!.path), 'NSX-skin');
    expect(
      Directory('${root.path}/NSX').existsSync(),
      isFalse,
      reason: 'no directory named after the asset stem is created',
    );
    await expectLater(
      storage.removeSkin('NSX-skin'),
      throwsA(isA<Exception>()),
      reason: 'the bundled original stays removal protected',
    );
  });

  test('startup seeds the skin id a repository-named archive declares even '
      'when an unrelated local directory carries the archive name', () async {
    bundledAssetSkinIds = ['streamline-js'];
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    _installSkin(root, 'unrelated-skin', directory: 'streamline-js');
    final unrelatedFiles = _snapshot(Directory('${root.path}/streamline-js'));
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );

    await storage.initialize(downloadRemote: false);

    expect(
      File('${root.path}/streamline.js/index.html').existsSync(),
      isTrue,
      reason:
          'P2-ARCHIVE-SEED: an unrelated directory named after the archive '
          'does not suppress seeding the skin id the archive declares',
    );
    expect(storage.getSkin('streamline.js')!.isBundled, isTrue);
    expect(_snapshot(Directory('${root.path}/streamline-js')), unrelatedFiles);
    expect(storage.getSkin('unrelated-skin'), isNotNull);
    await expectLater(
      storage.removeSkin('streamline.js'),
      throwsA(isA<Exception>()),
      reason: 'the seeded declared id stays removal protected',
    );
  });

  test('startup seeding skips the skin id a legacy local directory elsewhere '
      'provides when the archive is named after its repository', () async {
    bundledAssetSkinIds = ['streamline-js'];
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    _installSkin(
      root,
      'streamline.js',
      version: '0.8.0',
      directory: 'legacy-streamline',
    );
    final legacyFiles = _snapshot(Directory('${root.path}/legacy-streamline'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason:
          'the declared id that a legacy local directory provides gets no '
          'canonical asset copy',
    );
    expect(_snapshot(Directory('${root.path}/legacy-streamline')), legacyFiles);
    expect(storage.getSkin('streamline.js')!.isBundled, isFalse);
    expect(p.basename(storage.defaultSkin!.path), 'legacy-streamline');
    expect(settings.defaultSkinId, 'streamline.js');
  });

  test('startup seeding skips the skin id a recorded foreign source reserves '
      'when the archive is named after its repository', () async {
    bundledAssetSkinIds = ['streamline-js'];
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    _writeMetadata(root, {
      'streamline.js': _metadata(
        'streamline.js',
        'github_release:acme/streamline-fork@v1.0.0',
      ),
    });
    final metadataBefore = _readMetadataFile(root);
    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );

    await storage.initialize(downloadRemote: false);

    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason:
          'the recorded source reserves the declared id while its directory '
          'is missing',
    );
    expect(_readMetadataFile(root), metadataBefore);
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('streamline.js')),
      reason: 'the skipped seed records no asset provenance',
    );
  });

  test('an archive the asset bundle cannot read revokes the declared id of a '
      'candidate listed before it', () async {
    bundledAssetSkinIds = ['streamline-js', 'broken-repo'];
    final archive = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = archive;
    _seedArchivePackage(root, 'streamline.js', archive);
    final installedFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('streamline.js')!.isBundled,
      isFalse,
      reason:
          'P2-FAILCLOSED-UNREADABLE: the listed archive that cannot be read '
          'revokes the declared id of the matching candidate listed before it',
    );
    expect(
      _snapshot(Directory('${root.path}/streamline.js')),
      installedFiles,
      reason: 'the unverifiable installed package keeps its files',
    );
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(storage.defaultSkin!.path), 'streamline.js');
    expect(storage.getSkin('streamline.js')!.reaMetadata, isNull);
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('streamline.js')),
      reason: 'no asset provenance is recorded for a partial discovery',
    );
    expect(
      Directory('${root.path}/broken-repo').existsSync(),
      isFalse,
      reason: 'the unreadable archive contributes no skin id',
    );
    await storage.removeSkin('streamline.js');
    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason: 'the package is not adopted as the canonical bundled original',
    );
  });

  test('a malformed archive listed after a matching candidate does not '
      'certify the installed copy', () async {
    bundledAssetSkinIds = ['streamline-js', 'broken-repo'];
    final archive = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = archive;
    final unrelated = _skinZip(id: 'other-skin', html: 'other');
    bundledAssetArchives['assets/bundled_skins/broken-repo.zip'] =
        Uint8List.sublistView(unrelated, 0, (unrelated.length * 0.6).round());
    _seedArchivePackage(root, 'streamline.js', archive);
    final installedFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('streamline.js')!.isBundled,
      isFalse,
      reason:
          'P2-FAILCLOSED-MALFORMED: a listed archive that cannot be parsed '
          'revokes the declared id of the candidate inspected before it',
    );
    expect(
      _snapshot(Directory('${root.path}/streamline.js')),
      installedFiles,
      reason: 'the unverifiable installed package keeps its files',
    );
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(storage.defaultSkin!.path), 'streamline.js');
    expect(storage.getSkin('streamline.js')!.reaMetadata, isNull);
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('streamline.js')),
      reason: 'no asset provenance is recorded for a partial discovery',
    );
    await storage.removeSkin('streamline.js');
    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason: 'the package is not adopted as the canonical bundled original',
    );
  });

  test('two listed archives declaring one id leave the installed copy '
      'unclassified even when one candidate matches its bytes', () async {
    bundledAssetSkinIds = ['streamline-js', 'streamline-fork'];
    final archive = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] = archive;
    bundledAssetArchives['assets/bundled_skins/streamline-fork.zip'] = _skinZip(
      id: 'streamline.js',
      root: 'streamline.js',
      version: '0.9.1',
      html: 'fork-0.9',
    );
    _seedArchivePackage(root, 'streamline.js', archive);
    final installedFiles = _snapshot(Directory('${root.path}/streamline.js'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');
    final storage = WebUIStorage(settings, webUIDir: root);

    await storage.initialize(downloadRemote: false);

    expect(
      storage.getSkin('streamline.js')!.isBundled,
      isFalse,
      reason:
          'two listed archives declaring one id are ambiguous, so the '
          'matching bytes of one candidate prove nothing',
    );
    expect(
      _snapshot(Directory('${root.path}/streamline.js')),
      installedFiles,
      reason:
          'the ambiguous discovery neither reseeds nor modifies the package',
    );
    expect(settings.defaultSkinId, 'streamline.js');
    expect(p.basename(storage.defaultSkin!.path), 'streamline.js');
    expect(storage.getSkin('streamline.js')!.reaMetadata, isNull);
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('streamline.js')),
      reason: 'an ambiguous declaration records no asset provenance',
    );
    await storage.removeSkin('streamline.js');
    expect(
      Directory('${root.path}/streamline.js').existsSync(),
      isFalse,
      reason: 'the ambiguous package stays removable',
    );
  });

  test('a cross-source reverse collision keeps the user-installed fork at '
      'startup and reports it for an explicit update check while unrelated '
      'bundled skins update', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/release-skin',
        'skinId': 'alpha',
      },
      {'type': 'github_release', 'repo': 'acme/other-skin', 'skinId': 'gamma'},
    ];
    _installSkin(root, 'alpha', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/fork-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, []);
    final forkFiles = _snapshot(Directory('${root.path}/alpha'));
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'canonical-2',
    );
    github.releases['acme/other-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'gamma',
      version: '1.0.0',
      html: 'gamma-1',
    );
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'alpha',
      version: '3.0.0',
      html: 'fork-3',
    );

    final records = <LogRecord>[];
    final logSubscription = Logger.root.onRecord.listen(records.add);
    final storage = WebUIStorage(settings, webUIDir: root);
    try {
      await http.runWithClient(
        () => storage.initialize(downloadRemote: true),
        () => github.client,
      );
    } finally {
      await logSubscription.cancel();
    }

    expect(
      _snapshot(Directory('${root.path}/alpha')),
      forkFiles,
      reason:
          'startup keeps the fork files instead of replacing them with '
          'the canonical package',
    );
    final metadataAfterStartup = _readMetadata(root);
    expect(
      metadataAfterStartup.keys,
      unorderedEquals(['alpha', 'gamma']),
      reason:
          'startup adds source tracking only for the unrelated bundled skin, '
          'never for the canonical package that collided',
    );
    expect(
      metadataAfterStartup['alpha']['sourceUrl'],
      'github_release:acme/fork-skin@v1.0.0',
      reason:
          'startup keeps the fork source metadata instead of adopting the '
          'canonical source',
    );
    expect(
      records.any(
        (record) => _reportsCrossSourceConflict(
          record.error,
          skinId: 'alpha',
          existingSource: 'acme/fork-skin',
          incomingSource: 'acme/release-skin',
        ),
      ),
      isTrue,
      reason: 'startup reports the canonical cross-source collision',
    );
    expect(
      storage.getSkin('alpha')!.isBundled,
      isFalse,
      reason: 'startup does not mark the user-installed fork as bundled',
    );
    expect(
      _readRemoteBundledRegistry(root),
      ['gamma'],
      reason:
          'the fork is not registered as bundled while the unrelated '
          'bundled skin is',
    );
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.defaultSkin?.id, 'alpha');
    expect(
      storage.getSkin('gamma')!.version,
      '1.0.0',
      reason: 'an unrelated bundled skin installs at startup',
    );
    expect(storage.getSkin('gamma')!.isBundled, isTrue);

    github.releases['acme/other-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'gamma',
      version: '2.0.0',
      html: 'gamma-2',
    );
    final report = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );

    final canonical = report.results.singleWhere(
      (result) => result.item == 'acme/release-skin',
    );
    expect(
      canonical.status,
      RemoteUpdateStatus.failed,
      reason:
          'the explicit update check reports the canonical cross-source '
          'collision in place of an updated status',
    );
    expect(
      _reportsCrossSourceConflict(
        canonical.error,
        skinId: 'alpha',
        existingSource: 'acme/fork-skin',
        incomingSource: 'acme/release-skin',
      ),
      isTrue,
      reason:
          'the reported conflict identifies the manifest id and both '
          'sources',
    );
    expect(
      report.results
          .singleWhere((result) => result.item == 'acme/other-skin')
          .status,
      RemoteUpdateStatus.updated,
      reason: 'an unrelated bundled skin still updates during the collision',
    );
    expect(
      report.results.singleWhere((result) => result.item == 'alpha').status,
      RemoteUpdateStatus.updated,
      reason: 'the fork still updates from its own source',
    );
    expect(storage.getSkin('alpha')!.version, '3.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>fork-3</html>');
    expect(
      _readMetadata(root)['alpha']['sourceUrl'],
      'github_release:acme/fork-skin@v3.0.0',
    );
    expect(storage.getSkin('alpha')!.isBundled, isFalse);
    expect(storage.getSkin('gamma')!.version, '2.0.0');
    expect(_readRemoteBundledRegistry(root), ['gamma']);
    expect(
      settings.defaultSkinId,
      'alpha',
      reason: 'the fork retains selection after the canonical conflict',
    );

    await storage.removeSkin('alpha');
    expect(
      Directory('${root.path}/alpha').existsSync(),
      isFalse,
      reason: 'the user-installed fork remains removable',
    );
    expect(storage.getSkin('gamma')!.version, '2.0.0');
  });

  test('a local installation that declares a configured skin id in a renamed '
      'directory blocks the canonical package from superseding it', () async {
    _installSkin(root, 'alpha', directory: 'alpha-local', version: '1.0.0');
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    final localFiles = _snapshot(Directory('${root.path}/alpha-local'));
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'canonical-2',
    );

    final storage = WebUIStorage(settings, webUIDir: root);
    await http.runWithClient(
      () => storage.initialize(downloadRemote: true),
      () => github.client,
    );

    expect(
      Directory('${root.path}/alpha').existsSync(),
      isFalse,
      reason:
          'the canonical package does not add a second directory for an id '
          'that a renamed local installation already provides',
    );
    expect(_snapshot(Directory('${root.path}/alpha-local')), localFiles);
    expect(
      File('${root.path}/.rea_metadata.json').existsSync(),
      isFalse,
      reason: 'the local installation stays without a recorded source',
    );
    expect(settings.defaultSkinId, 'alpha');
    expect(p.basename(storage.defaultSkin!.path), 'alpha-local');
    expect(storage.getSkin('alpha')!.isBundled, isFalse);

    final report = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(
      report.single.status,
      RemoteUpdateStatus.failed,
      reason: 'an explicit update check reports the same collision',
    );
    expect(
      _reportsCrossSourceConflict(
        report.single.error,
        skinId: 'alpha',
        incomingSource: 'acme/release-skin',
      ),
      isTrue,
    );
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    expect(_snapshot(Directory('${root.path}/alpha-local')), localFiles);
    expect(
      File('${root.path}/.rea_metadata.json').existsSync(),
      isFalse,
      reason: 'the rejected canonical install records no source',
    );
    expect(settings.defaultSkinId, 'alpha');

    await storage.removeSkin('alpha');
    expect(Directory('${root.path}/alpha-local').existsSync(), isFalse);
  });

  test('a failed cross-source collision leaves files and source state '
      'unchanged and the fork updates only its own version', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/release-skin',
        'skinId': 'alpha',
      },
    ];
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'delta', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/fork-skin@v1.0.0'),
      'delta': _metadata('delta', 'github_release:acme/delta-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, []);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('alpha');
    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'canonical-2',
    );
    final storage = WebUIStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    final rootBefore = _snapshot(root);
    final metadataBefore = _readMetadata(root);
    final report = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );

    expect(report.single.item, 'acme/release-skin');
    expect(
      report.single.status,
      RemoteUpdateStatus.failed,
      reason:
          'the canonical install reports the cross-source conflict instead '
          'of overwriting the fork',
    );
    expect(
      _reportsCrossSourceConflict(
        report.single.error,
        skinId: 'alpha',
        existingSource: 'acme/fork-skin',
        incomingSource: 'acme/release-skin',
      ),
      isTrue,
      reason:
          'the reported conflict identifies the manifest id and both '
          'sources',
    );
    expect(
      _snapshot(root),
      rootBefore,
      reason:
          'a failed cross-source collision leaves existing files and '
          'tracking data unchanged',
    );
    expect(
      _readMetadata(root),
      equals(metadataBefore),
      reason:
          'a failed cross-source collision leaves source metadata unchanged',
    );
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.getSkin('alpha')!.isBundled, isFalse);
    expect(_readRemoteBundledRegistry(root), isEmpty);

    final deltaFiles = _snapshot(Directory('${root.path}/delta'));
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    final updateReport = await http.runWithClient(
      () => storage.checkForSkinUpdates(),
      () => github.client,
    );

    expect(
      updateReport.results
          .singleWhere((result) => result.item == 'alpha')
          .status,
      RemoteUpdateStatus.updated,
      reason: 'the fork still updates from its own source after the conflict',
    );
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>fork-2</html>');
    final metadataAfter = _readMetadata(root);
    expect(
      metadataAfter['alpha']['sourceUrl'],
      'github_release:acme/fork-skin@v2.0.0',
    );
    expect(metadataAfter['alpha']['installedVersion'], '2.0.0');
    expect(
      metadataAfter['delta']['sourceUrl'],
      'github_release:acme/delta-skin@v1.0.0',
      reason: 'the fork update leaves unrelated source tracking data unchanged',
    );
    expect(
      metadataAfter['delta']['installedAt'],
      metadataBefore['delta']['installedAt'],
      reason: 'the fork update does not reinstall unrelated skins',
    );
    expect(metadataAfter['delta']['installedVersion'], isNull);
    expect(
      _snapshot(Directory('${root.path}/delta')),
      deltaFiles,
      reason: 'the fork update leaves unrelated installed files unchanged',
    );
    expect(_readRemoteBundledRegistry(root), isEmpty);
    expect(storage.getSkin('alpha')!.isBundled, isFalse);
  });

  test('concurrent cross-source installs of one manifest id from two sources '
      'cannot both succeed', () async {
    final storage = await openStorage();
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'canonical-1',
    );
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    final canonicalUrl = _assetUrl('acme/release-skin', 'v1.0.0', 'skin.zip');
    final canonicalStarted = Completer<void>();
    final canonicalGate = Completer<void>();
    github.downloadStartHooks[canonicalUrl] = () =>
        _completeOnce(canonicalStarted);
    github.downloadGates[canonicalUrl] = canonicalGate;

    await http.runWithClient(() async {
      final canonical = storage.installFromGitHubRelease('acme/release-skin');
      await canonicalStarted.future;
      await storage.installFromGitHubRelease('acme/fork-skin');
      final canonicalRejected = expectLater(
        canonical,
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'acme/fork-skin',
            incomingSource: 'acme/release-skin',
          ),
        ),
        reason:
            'the install that arrives after a different source completed is '
            'rejected instead of overwriting it',
      );
      canonicalGate.complete();
      await canonicalRejected;
    }, () => github.client);

    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>fork-2</html>');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/fork-skin@v2.0.0',
      reason: 'the installed files and source metadata belong to one source',
    );
    expect(tempRoot.listSync(), isEmpty);
  });

  test('a configured cross-source install waits for a destination commit in '
      'progress and is then rejected without touching the files', () async {
    final storage = _GatedCommitStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    github.releases['acme/release-skin'] = _Release(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'canonical-1',
    );
    storage.gateOnMoveOf('fork-2');
    storage.observeContenderQueued();

    await http.runWithClient(() async {
      final fork = storage.installFromGitHubRelease('acme/fork-skin');
      await storage.commitStarted.future;
      final canonical = _captureInstallError(
        storage.installFromGitHubRelease('acme/release-skin'),
      );
      await storage.contenderQueued.future;
      storage.commitGate.complete();
      await fork;
      final canonicalError = await canonical;
      expect(
        _finalInstallationState(root, 'alpha'),
        'files:<html>fork-2</html>|'
        'manifest:{"id":"alpha","name":"alpha","version":"2.0.0"}|'
        'provenance:github_release:acme/fork-skin@v2.0.0|records:alpha',
        reason:
            'the queued install leaves the files and the provenance of the '
            'committing source as the only installation',
      );
      expect(
        canonicalError,
        _crossSourceConflict(
          skinId: 'alpha',
          existingSource: 'acme/fork-skin',
          incomingSource: 'acme/release-skin',
        ),
        reason:
            'a same-id install from another source is rejected after waiting '
            'for the destination commit instead of overwriting it',
      );
    }, () => github.client);

    expect(_skinFile(root, 'alpha', 'index.html'), '<html>fork-2</html>');
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/fork-skin@v2.0.0',
      reason: 'the winning source owns both the files and the source metadata',
    );
    expect(_readMetadata(root)['alpha']['installedVersion'], '2.0.0');
    expect(
      Directory('${root.path}/.webui-install-staging').existsSync(),
      isFalse,
      reason: 'the rejected install leaves no staging directory behind',
    );
  });

  test('a fork update in progress blocks a same-id install from another source '
      'and only one source owns the installation', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/fork-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, []);
    final storage = _GatedCommitStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/fork-skin@v1.0.0',
      reason: 'the existing installation is tracked by its own fork source',
    );
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    github.releases['acme/competitor-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'alpha',
      version: '3.0.0',
      html: 'competitor-3',
    );
    storage.gateOnCopyOf('fork-2');
    storage.observeContenderQueued();

    await http.runWithClient(() async {
      final fork = storage.installFromGitHubRelease('acme/fork-skin');
      await storage.commitStarted.future;
      final competitor = _captureInstallError(
        storage.installFromGitHubRelease('acme/competitor-skin'),
      );
      await storage.contenderQueued.future;
      storage.commitGate.complete();
      await fork;
      final competitorError = await competitor;
      expect(
        _finalInstallationState(root, 'alpha'),
        'files:<html>fork-2</html>|'
        'manifest:{"id":"alpha","name":"alpha","version":"2.0.0"}|'
        'provenance:github_release:acme/fork-skin@v2.0.0|records:alpha',
        reason:
            'the competing install leaves the files and the provenance of the '
            'updating source as the only installation',
      );
      expect(
        competitorError,
        _crossSourceConflict(
          skinId: 'alpha',
          existingSource: 'acme/fork-skin',
          incomingSource: 'acme/competitor-skin',
        ),
        reason:
            'the competing install runs its guard after the update published '
            'its files and source',
      );
    }, () => github.client);

    expect(_skinFile(root, 'alpha', 'index.html'), '<html>fork-2</html>');
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/fork-skin@v2.0.0',
      reason: 'the losing source leaves no tracking data behind',
    );
    expect(_readMetadata(root).keys, ['alpha']);
    expect(tempRoot.listSync(), isEmpty);
  });

  test('a same-id install that reaches the destination gate while another '
      'source commits is refused and only the published source owns the '
      'installation', () async {
    final storage = _GatedCommitStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );
    github.releases['acme/competitor-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'alpha',
      version: '3.0.0',
      html: 'competitor-3',
    );
    storage.gateAfterMoveOf('fork-2');
    storage.observeContenderQueued();

    await http.runWithClient(() async {
      final published = storage.installFromGitHubRelease('acme/fork-skin');
      await storage.commitPublished.future;
      final contender = _captureInstallError(
        storage.installFromGitHubRelease('acme/competitor-skin'),
      );
      await storage.contenderQueued.future;
      storage.commitGate.complete();
      await published;
      final contenderError = await contender;
      expect(
        _finalInstallationState(root, 'alpha'),
        'files:<html>fork-2</html>|'
        'manifest:{"id":"alpha","name":"alpha","version":"2.0.0"}|'
        'provenance:github_release:acme/fork-skin@v2.0.0|records:alpha',
        reason:
            'PROBE-VIOLATION final-owner: the installed files and the '
            'recorded provenance must belong to the source whose installation '
            'was published, not to a later contender',
      );
      expect(
        contenderError,
        _crossSourceConflict(
          skinId: 'alpha',
          existingSource: 'acme/fork-skin',
          incomingSource: 'acme/competitor-skin',
        ),
        reason:
            'PROBE-VIOLATION unpublished-source: a contender that is refused '
            'while another source has committed the files must be told which '
            'installed source it collided with',
      );
    }, () => github.client);

    expect(_readMetadata(root)['alpha']['installedVersion'], '2.0.0');
    expect(storage.installedSkins.map((skin) => skin.id), ['alpha']);
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/fork-skin@v2.0.0',
      reason: 'the published source keeps its own provenance record',
    );
    expect(tempRoot.listSync(), isEmpty);
  });

  test('a same-id skin from a different direct URL is rejected while its own '
      'URL reinstalls it in place', () async {
    const originalUrl = 'https://skins.example.com/alpha.zip';
    const forkUrl = 'https://mirror.example.com/alpha.zip';
    final storage = await openStorage();
    github.urls[originalUrl] = _UrlAsset(id: 'alpha', etag: 'original-1');
    await http.runWithClient(
      () => storage.installFromUrl(originalUrl),
      () => github.client,
    );
    expect(storage.getSkin('alpha'), isNotNull);
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);

    github.urls[forkUrl] = _UrlAsset(id: 'alpha', etag: 'fork-1');
    await http.runWithClient(
      () => expectLater(
        storage.installFromUrl(forkUrl),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: originalUrl,
            incomingSource: forkUrl,
          ),
        ),
        reason:
            'a direct distribution URL is a distinct source even when the '
            'package content is otherwise valid',
      ),
      () => github.client,
    );

    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(_readMetadataFile(root), metadataBefore);
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      originalUrl,
      reason: 'the rejected URL does not adopt the installed skin',
    );

    github.urls[originalUrl] = _UrlAsset(id: 'alpha', etag: 'original-2');
    await http.runWithClient(
      () => storage.installFromUrl(originalUrl),
      () => github.client,
    );
    expect(
      _readMetadata(root)['alpha']['etag'],
      'original-2',
      reason: 'the same URL still reinstalls and refreshes its own record',
    );
    expect(_readMetadata(root)['alpha']['sourceUrl'], originalUrl);
  });

  test('an equal validator from a configured branch does not report a fork '
      'package as already current and does not rewrite its record', () async {
    configuredSources = [
      {
        'type': 'github_branch',
        'repo': 'acme/release-skin',
        'branch': 'main',
        'skinId': 'alpha',
      },
    ];
    github.branches['acme/fork-skin@dist'] = _Branch(
      id: 'alpha',
      etag: 'shared-validator',
    );
    final storage = await openStorage();
    await http.runWithClient(
      () => storage.installFromGitHub('acme/fork-skin', branch: 'dist'),
      () => github.client,
    );
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_branch:acme/fork-skin@dist',
    );
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    final metadataBefore = _readMetadataFile(root);

    github.branches['acme/release-skin@main'] = _Branch(
      id: 'alpha',
      etag: 'shared-validator',
    );
    final records = <LogRecord>[];
    final logSubscription = Logger.root.onRecord.listen(records.add);
    final restarted = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    try {
      await http.runWithClient(
        () => restarted.initialize(downloadRemote: true),
        () => github.client,
      );
    } finally {
      await logSubscription.cancel();
    }

    expect(
      _snapshot(Directory('${root.path}/alpha')),
      alphaFiles,
      reason:
          'the matching validator does not let the configured source report '
          'the fork package as its own current release',
    );
    expect(
      _readMetadataFile(root),
      metadataBefore,
      reason:
          'the cache check is guarded before it rewrites the fork timestamp',
    );
    expect(
      records.any(
        (record) => _reportsCrossSourceConflict(
          record.error,
          skinId: 'alpha',
          existingSource: 'acme/fork-skin',
          incomingSource: 'acme/release-skin',
        ),
      ),
      isTrue,
      reason: 'startup reports the equal-validator conflict',
    );
    expect(restarted.getSkin('alpha')!.isBundled, isFalse);

    final report = await http.runWithClient(
      () => restarted.checkForSkinUpdates(),
      () => github.client,
    );
    expect(
      report.results
          .singleWhere((result) => result.item == 'acme/release-skin')
          .status,
      RemoteUpdateStatus.failed,
      reason: 'an explicit update check reports the same conflict',
    );
    final metadataAfter = _readMetadata(root)['alpha'] as Map<String, dynamic>;
    final metadataBeforeJson =
        jsonDecode(metadataBefore)['alpha'] as Map<String, dynamic>;
    expect(
      metadataAfter['sourceUrl'],
      'github_branch:acme/fork-skin@dist',
      reason: 'the fork keeps its own source record after both checks',
    );
    expect(
      metadataAfter['installedAt'],
      metadataBeforeJson['installedAt'],
      reason: 'the conflicting checks never reinstall the fork package',
    );
    expect(metadataAfter['installedVersion'], '1.0.0');
    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
  });

  test('a local package with no recorded source is not adopted by an '
      'unrelated publisher', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    final storage = await openStorage();
    final alphaFiles = _snapshot(Directory('${root.path}/alpha'));
    github.releases['acme/unknown-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'unknown-2',
    );

    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/unknown-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'a local package that this app does not track',
            incomingSource: 'acme/unknown-skin',
          ),
        ),
        reason:
            'a publisher that does not own the configured skin id still '
            'cannot adopt an untracked local package',
      ),
      () => github.client,
    );

    expect(_snapshot(Directory('${root.path}/alpha')), alphaFiles);
    expect(storage.getSkin('alpha')!.reaMetadata, isNull);
    expect(File('${root.path}/.rea_metadata.json').existsSync(), isFalse);

    await storage.removeSkin('alpha');
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/unknown-skin'),
      () => github.client,
    );
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(
      storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
      'github_release:acme/unknown-skin@v2.0.0',
    );
  });

  test(
    'a local file install cannot replace a protected bundled skin',
    () async {
      bundledAssetSkinIds = ['asset-skin'];
      bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
        id: 'asset-skin',
        version: '0.9.0',
        html: 'asset-0.9',
      );
      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: root,
      );
      await storage.initialize(downloadRemote: false);
      final assetFiles = _snapshot(Directory('${root.path}/asset-skin'));
      final localZip = File('${root.path}/local-fork.zip')
        ..writeAsBytesSync(
          _skinZip(id: 'asset-skin', version: '2.0.0', html: 'local-2'),
        );

      await expectLater(
        storage.installFromPath(localZip.path),
        throwsA(
          _crossSourceConflict(
            skinId: 'asset-skin',
            existingSource: 'the bundled skins shipped with the app',
          ),
        ),
        reason: 'a local path cannot bypass the protection of a bundled skin',
      );

      expect(_snapshot(Directory('${root.path}/asset-skin')), assetFiles);
      expect(storage.getSkin('asset-skin')!.version, '0.9.0');
      expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
      await expectLater(
        storage.removeSkin('asset-skin'),
        throwsA(isA<Exception>()),
      );
    },
  );

  test(
    'a local file install still replaces an untracked local package',
    () async {
      final storage = await openStorage();
      final firstZip = File('${root.path}/first.zip')
        ..writeAsBytesSync(
          _skinZip(id: 'local-skin', version: '1.0.0', html: 'local-1'),
        );
      final secondZip = File('${root.path}/second.zip')
        ..writeAsBytesSync(
          _skinZip(id: 'local-skin', version: '2.0.0', html: 'local-2'),
        );

      await storage.installFromPath(firstZip.path);
      await storage.installFromPath(secondZip.path);

      expect(storage.getSkin('local-skin')!.version, '2.0.0');
      expect(
        _skinFile(root, 'local-skin', 'index.html'),
        '<html>local-2</html>',
      );
      expect(storage.getSkin('local-skin')!.isBundled, isFalse);
    },
  );

  test(
    'a local package cannot replace a skin installed from a remote source',
    () async {
      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: root,
      );
      await storage.initialize(downloadRemote: false);
      github.releases['acme/unknown-skin'] = _Release(
        tag: 'v1.0.0',
        id: 'alpha',
        version: '1.0.0',
        html: 'remote-1',
      );
      await http.runWithClient(
        () => storage.installFromGitHubRelease('acme/unknown-skin'),
        () => github.client,
      );
      final remoteFiles = _snapshot(Directory('${root.path}/alpha'));
      final metadataBefore = _readMetadataFile(root);
      expect(
        storage.getSkin('alpha')!.isBundled,
        isFalse,
        reason: 'an unconfigured source installs a removable skin',
      );
      final localZip = File('${root.path}/local-fork.zip')
        ..writeAsBytesSync(
          _skinZip(id: 'alpha', version: '9.0.0', html: 'local-9'),
        );

      await expectLater(
        storage.installFromPath(localZip.path),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'acme/unknown-skin',
          ),
        ),
        reason:
            'a local path that provides no source cannot replace a known '
            'remote installation and keep its source record',
      );

      expect(
        _snapshot(Directory('${root.path}/alpha')),
        remoteFiles,
        reason: 'the rejected local package leaves the remote files intact',
      );
      expect(_readMetadataFile(root), metadataBefore);
      expect(
        storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
        'github_release:acme/unknown-skin@v1.0.0',
      );

      github.releases['acme/unknown-skin'] = _Release(
        tag: 'v3.0.0',
        id: 'alpha',
        version: '3.0.0',
        html: 'remote-3',
      );
      final report = await http.runWithClient(
        () => storage.checkForSkinUpdates(),
        () => github.client,
      );
      expect(
        report.results.singleWhere((result) => result.item == 'alpha').status,
        RemoteUpdateStatus.updated,
        reason: 'the remote source still updates its own installation',
      );
      expect(_skinFile(root, 'alpha', 'index.html'), '<html>remote-3</html>');
      await storage.removeSkin('alpha');
      expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    },
  );

  test(
    'the process-local diagnostics asset folder keeps a reserved skin id '
    'empty',
    skip: WebUIStorage.diagnosticsSkinEnabled
        ? false
        : 'requires --dart-define=diagnostics=true',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async {
            final key = const StringCodec().decodeMessage(message);
            if (key == null) return null;
            final archive = bundledAssetArchives[key];
            if (archive != null) return ByteData.sublistView(archive);
            final Object? payload = switch (key) {
              _sourcesAsset => configuredSources,
              _bundledManifestAsset => bundledAssetSkinIds,
              _ => null,
            };
            if (payload != null) {
              return ByteData.sublistView(
                Uint8List.fromList(utf8.encode(jsonEncode(payload))),
              );
            }
            final file = key.startsWith('assets/ble-reconnect-diagnostics/')
                ? File(key)
                : null;
            if (file == null || !file.existsSync()) return null;
            return ByteData.sublistView(file.readAsBytesSync());
          });
      _writeMetadata(root, {
        'ble-reconnect-diagnostics': _metadata(
          'ble-reconnect-diagnostics',
          'github_release:acme/diagnostics-fork@v1.0.0',
        ),
      });
      final metadataBefore = _readMetadataFile(root);
      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: root,
      );
      await storage.initialize(downloadRemote: false);

      expect(
        Directory('${root.path}/ble-reconnect-diagnostics').existsSync(),
        isFalse,
        reason:
            'PROBE-VIOLATION diagnostics-seed-reservation: the recorded source '
            'keeps the diagnostics skin id',
      );
      expect(_readMetadataFile(root), metadataBefore);
      expect(storage.getSkin('ble-reconnect-diagnostics'), isNull);
      final registry = File('${root.path}/.bundled_asset_registry.json');
      expect(
        registry.existsSync()
            ? (jsonDecode(registry.readAsStringSync()) as List)
            : const [],
        isNot(contains('ble-reconnect-diagnostics')),
        reason: 'the reserved skin id is not recorded as an asset seed',
      );
    },
  );

  test('a local package cannot fill the missing directory of a recorded '
      'canonical asset seed', () async {
    bundledAssetSkinIds = ['asset-skin'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/asset-source',
        'skinId': 'asset-skin',
      },
    ];
    github.releases['acme/asset-source'] = _Release(
      tag: 'v1.0.0',
      id: 'asset-skin',
      version: '1.0.0',
      html: 'canonical-1',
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
    expect(
      _readMetadata(root)['asset-skin']['sourceUrl'],
      'github_release:acme/asset-source@v1.0.0',
      reason: 'the recorded canonical seed owns the skin id',
    );
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
    final metadataBefore = _readMetadataFile(root);
    final registryBefore = File('${root.path}/.bundled_asset_registry.json')
        .readAsStringSync();

    Directory('${root.path}/asset-skin').deleteSync(recursive: true);
    final localZip = File('${root.path}/local-fork.zip')
      ..writeAsBytesSync(
        _skinZip(id: 'asset-skin', version: '9.0.0', html: 'local-9'),
      );

    await expectLater(
      storage.installFromPath(localZip.path, overwriteIfExists: false),
      throwsA(
        _crossSourceConflict(
          skinId: 'asset-skin',
          existingSource: 'acme/asset-source',
        ),
      ),
      reason:
          'PROBE-VIOLATION local-seed-fill: the recorded canonical source '
          'keeps the missing directory instead of accepting local files',
    );
    expect(
      Directory('${root.path}/asset-skin').existsSync(),
      isFalse,
      reason: 'the refused local install leaves the missing directory alone',
    );
    expect(_readMetadataFile(root), metadataBefore);
    expect(
      File('${root.path}/.bundled_asset_registry.json').readAsStringSync(),
      registryBefore,
    );

    github.releases['acme/asset-source'] = _Release(
      tag: 'v2.0.0',
      id: 'asset-skin',
      version: '2.0.0',
      html: 'canonical-2',
    );
    final repaired = await http.runWithClient(
      () => storage.checkRemoteBundledSkins(),
      () => github.client,
    );
    expect(
      repaired.single.status,
      RemoteUpdateStatus.updated,
      reason: 'the recorded canonical source still repairs its own package',
    );
    expect(
      _skinFile(root, 'asset-skin', 'index.html'),
      '<html>canonical-2</html>',
    );
    expect(
      _readMetadata(root)['asset-skin']['sourceUrl'],
      'github_release:acme/asset-source@v2.0.0',
    );
    expect(storage.getSkin('asset-skin')!.isBundled, isTrue);
  });

  test('a recorded source keeps its skin id while its package is missing so a '
      'foreign source cannot take the record over', () async {
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    _writeRemoteBundledRegistry(root, ['alpha']);
    final storage = await openStorage();
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );

    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/fork-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'acme/release-skin',
            incomingSource: 'acme/fork-skin',
          ),
        ),
        reason:
            'the recorded source reserves the skin id even when no package '
            'files remain',
      ),
      () => github.client,
    );

    expect(_readMetadataFile(root), metadataBefore);
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);

    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/release-skin'),
      () => github.client,
    );
    expect(storage.getSkin('alpha')!.version, '2.0.0');
    expect(
      _readMetadata(root)['alpha']['sourceUrl'],
      'github_release:acme/release-skin@v2.0.0',
      reason: 'the recorded source still repairs its own installation',
    );
  });

  test('a recorded foreign source keeps a missing bundled asset id so asset '
      'seeding neither fills nor claims it', () async {
    bundledAssetSkinIds = ['asset-skin', 'other-asset'];
    bundledAssetArchives['assets/bundled_skins/asset-skin.zip'] = _skinZip(
      id: 'asset-skin',
      html: 'canonical',
    );
    bundledAssetArchives['assets/bundled_skins/other-asset.zip'] = _skinZip(
      id: 'other-asset',
      html: 'other',
    );
    _writeMetadata(root, {
      'asset-skin': _metadata(
        'asset-skin',
        'github_release:acme/asset-fork@v1.0.0',
      ),
    });
    final metadataBefore = _readMetadataFile(root);

    final storage = WebUIStorage(
      SettingsController(MockSettingsService()),
      webUIDir: root,
    );
    await storage.initialize(downloadRemote: false);

    expect(
      Directory('${root.path}/asset-skin').existsSync(),
      isFalse,
      reason:
          'PROBE-VIOLATION asset-seed-reservation: retained ownership of the '
          'skin id outlives the missing package directory',
    );
    expect(_readMetadataFile(root), metadataBefore);
    expect(storage.getSkin('asset-skin'), isNull);
    final registry = File('${root.path}/.bundled_asset_registry.json');
    expect(
      registry.existsSync()
          ? (jsonDecode(registry.readAsStringSync()) as List)
          : const [],
      isNot(contains('asset-skin')),
      reason: 'the reserved skin id is not recorded as an asset seed',
    );
    expect(
      _skinFile(root, 'other-asset', 'index.html'),
      '<html>other</html>',
      reason: 'an unreserved bundled asset still seeds at startup',
    );
  });

  test('an incomplete installation keeps its recorded source against another '
      'publisher and repairs from its own source', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _writeMetadata(root, {
      'alpha': _metadata('alpha', 'github_release:acme/release-skin@v1.0.0'),
    });
    File('${root.path}/alpha/index.html').deleteSync();
    final storage = await openStorage();
    final metadataBefore = _readMetadataFile(root);
    github.releases['acme/fork-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'fork-2',
    );

    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/fork-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'alpha',
            existingSource: 'acme/release-skin',
            incomingSource: 'acme/fork-skin',
          ),
        ),
      ),
      () => github.client,
    );
    expect(_readMetadataFile(root), metadataBefore);
    expect(
      File('${root.path}/alpha/index.html').existsSync(),
      isFalse,
      reason: 'the rejected publisher leaves the incomplete package alone',
    );

    github.releases['acme/release-skin'] = _Release(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'alpha-2',
    );
    await http.runWithClient(
      () => storage.installFromGitHubRelease('acme/release-skin'),
      () => github.client,
    );
    expect(_skinFile(root, 'alpha', 'index.html'), '<html>alpha-2</html>');
    expect(storage.getSkin('alpha')!.version, '2.0.0');
  });

  test('a migration-detached recovery proof does not transfer to a reused '
      'skin id', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final storage = await openStorage();
    expect(_readMetadata(root), isEmpty);

    File('${root.path}/beta/index.html')
        .writeAsStringSync('<html>reused</html>');
    github.releases['acme/nova-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'beta',
      version: '3.0.0',
      html: 'beta-3',
    );

    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/nova-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'beta',
            existingSource: 'a local package that this app does not track',
            incomingSource: 'acme/nova-skin',
          ),
        ),
        reason:
            'reusing the detached skin id with different content does not '
            'inherit the manual recovery proof',
      ),
      () => github.client,
    );
    expect(_skinFile(root, 'beta', 'index.html'), '<html>reused</html>');
    expect(storage.getSkin('beta')!.reaMetadata, isNull);

    final restarted = await openStorage();
    expect(restarted.getSkin('beta')!.reaMetadata, isNull);
    await http.runWithClient(
      () => expectLater(
        restarted.installFromGitHubRelease('acme/nova-skin'),
        throwsA(isA<UserFacingFormatException>()),
      ),
      () => github.client,
    );
    expect(
      File('${root.path}/.detached_recovery.json').existsSync(),
      isFalse,
      reason: 'a restart drops a proof that no longer matches the package',
    );
  });

  test('a detached-recovery proof is bound to the installation directory, not '
      'to the reused skin id', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final storage = await openStorage(settings: settings);
    expect(storage.getSkin('beta')!.reaMetadata, isNull);
    final proofFile = File('${root.path}/.detached_recovery.json');
    final proof = proofFile.readAsStringSync();
    expect(proof, contains('beta'));
    final betaContents = _contents(Directory('${root.path}/beta'));

    final restarted = await openStorage(settings: settings);
    expect(
      proofFile.readAsStringSync(),
      proof,
      reason: 'the proof of the untouched installation survives a restart',
    );

    _replaceWithIdenticalContents(Directory('${root.path}/beta'));
    expect(
      _contents(Directory('${root.path}/beta')),
      betaContents,
      reason: 'the replacement package carries identical bytes',
    );

    github.releases['acme/nova-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'beta',
      version: '3.0.0',
      html: 'beta-3',
    );
    await http.runWithClient(
      () => expectLater(
        restarted.installFromGitHubRelease('acme/nova-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'beta',
            existingSource: 'a local package that this app does not track',
            incomingSource: 'acme/nova-skin',
          ),
        ),
        reason:
            'a fresh directory with identical bytes is a different '
            'installation and does not inherit the recovery proof',
      ),
      () => github.client,
    );
    expect(_contents(Directory('${root.path}/beta')), betaContents);
    expect(_readMetadata(root), isEmpty);
    expect(settings.defaultSkinId, 'beta');
    expect(
      proofFile.existsSync(),
      isTrue,
      reason: 'the refused recovery keeps the recorded eligibility',
    );

    final third = await openStorage(settings: settings);
    expect(
      proofFile.existsSync(),
      isFalse,
      reason: 'a restart drops a proof that no longer matches the installation',
    );
    await http.runWithClient(
      () => expectLater(
        third.installFromGitHubRelease('acme/nova-skin'),
        throwsA(isA<UserFacingFormatException>()),
      ),
      () => github.client,
    );
    expect(_contents(Directory('${root.path}/beta')), betaContents);
    expect(_readMetadata(root), isEmpty);
    expect(settings.defaultSkinId, 'beta');
  });

  test('a failed replacement that restores the detached installation keeps '
      'its manual recovery eligibility across a restart', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final storage = _RollbackFailureStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    expect(storage.getSkin('beta')!.reaMetadata, isNull);
    final betaFiles = _snapshot(Directory('${root.path}/beta'));
    github.releases['acme/nova-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'beta',
      version: '3.0.0',
      html: 'beta-3',
    );

    await http.runWithClient(() async {
      await expectLater(
        storage.installFromGitHubRelease('acme/nova-skin'),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        _snapshot(Directory('${root.path}/beta')),
        betaFiles,
        reason: 'the rollback restores the original installation unchanged',
      );
    }, () => github.client);
    expect(_readMetadata(root), isEmpty);
    expect(settings.defaultSkinId, 'beta');

    final restarted = await openStorage(settings: settings);
    expect(restarted.getSkin('beta')!.reaMetadata, isNull);
    await http.runWithClient(
      () => expectLater(
        restarted.installFromGitHubRelease('acme/nova-skin'),
        completes,
        reason:
            'PROBE-VIOLATION rollback-recovery: the restored installation '
            'keeps its manual recovery eligibility',
      ),
      () => github.client,
    );

    expect(restarted.getSkin('beta')!.version, '3.0.0');
    expect(_skinFile(root, 'beta', 'index.html'), '<html>beta-3</html>');
    expect(
      _readMetadata(root)['beta']['sourceUrl'],
      'github_release:acme/nova-skin@v3.0.0',
      reason:
          'the restored installation keeps its manual recovery eligibility '
          'after the verified rollback and a restart',
    );
    expect(
      File('${root.path}/.detached_recovery.json').existsSync(),
      isFalse,
      reason: 'the successful recovery clears the recorded eligibility',
    );
    expect(settings.defaultSkinId, 'beta');
  });

  test('a directory recreated after a rolled-back replacement does not '
      'inherit the recovery eligibility', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final storage = _RollbackFailureStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    final betaContents = _contents(Directory('${root.path}/beta'));
    github.releases['acme/nova-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'beta',
      version: '3.0.0',
      html: 'beta-3',
    );

    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/nova-skin'),
        throwsA(isA<FileSystemException>()),
      ),
      () => github.client,
    );

    _replaceWithIdenticalContents(Directory('${root.path}/beta'));
    expect(
      _contents(Directory('${root.path}/beta')),
      betaContents,
      reason: 'the replacement package carries identical bytes',
    );

    final restarted = await openStorage(settings: settings);
    await http.runWithClient(
      () => expectLater(
        restarted.installFromGitHubRelease('acme/nova-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'beta',
            existingSource: 'a local package that this app does not track',
            incomingSource: 'acme/nova-skin',
          ),
        ),
        reason:
            'a directory recreated after the rollback is a different '
            'installation and does not inherit the recovery proof',
      ),
      () => github.client,
    );
    expect(_contents(Directory('${root.path}/beta')), betaContents);
    expect(_readMetadata(root), isEmpty);
    expect(settings.defaultSkinId, 'beta');
  });

  test('a failed local reinstall of a recreated identical-byte copy does not '
      'grant it the recovery eligibility', () async {
    _installSkin(root, 'beta', version: '0.2.2');
    _writeMetadata(root, {
      'beta': _metadata('beta', 'github_release:acme/release-skin@nova-v0.2.2'),
    });
    _writeRemoteBundledRegistry(root, ['beta']);
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('beta');
    final storage = _RollbackFailureStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    expect(storage.getSkin('beta')!.reaMetadata, isNull);
    final proofFile = File('${root.path}/.detached_recovery.json');
    final proof = proofFile.readAsStringSync();
    expect(proof, contains('beta'));
    final betaContents = _contents(Directory('${root.path}/beta'));

    _replaceWithIdenticalContents(Directory('${root.path}/beta'));
    expect(
      _contents(Directory('${root.path}/beta')),
      betaContents,
      reason: 'the recreated package carries identical bytes',
    );

    final localZip = File('${root.path}/local-beta.zip')
      ..writeAsBytesSync(
        _skinZip(id: 'beta', version: '9.0.0', html: 'local-9'),
      );
    await expectLater(
      storage.installFromPath(localZip.path),
      throwsA(isA<FileSystemException>()),
      reason: 'the local reinstall fails to publish and rolls back',
    );
    expect(
      _contents(Directory('${root.path}/beta')),
      betaContents,
      reason: 'the rollback restores the recreated copy unchanged',
    );
    expect(
      proofFile.readAsStringSync(),
      proof,
      reason:
          'PROBE-VIOLATION rollback-rebind-eligibility: the rolled-back '
          'recreated copy does not refresh the recovery proof',
    );

    github.releases['acme/nova-skin'] = _Release(
      tag: 'v3.0.0',
      id: 'beta',
      version: '3.0.0',
      html: 'beta-3',
    );
    await http.runWithClient(
      () => expectLater(
        storage.installFromGitHubRelease('acme/nova-skin'),
        throwsA(
          _crossSourceConflict(
            skinId: 'beta',
            existingSource: 'a local package that this app does not track',
            incomingSource: 'acme/nova-skin',
          ),
        ),
        reason:
            'the recreated copy does not inherit the manual recovery '
            'eligibility after the failed local reinstall',
      ),
      () => github.client,
    );
    expect(_contents(Directory('${root.path}/beta')), betaContents);
    expect(_readMetadata(root), isEmpty);
    expect(settings.defaultSkinId, 'beta');
    expect(proofFile.existsSync(), isTrue);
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
