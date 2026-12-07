import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/mirror_release_resolver.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import 'helpers/mock_settings_service.dart';

const _repo = 'decentespresso/streamline-js';
const _id = 'streamline.js';
const _cdn =
    'https://release-assets.githubusercontent.com/download?sig=synthetic';
final _now = DateTime.parse('2026-12-07T10:00:00Z');

Uint8List _skinZip(String id, String version) {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        '$id/skin-manifest.json',
        jsonEncode({'id': id, 'name': id, 'version': version}),
      ),
    )
    ..addFile(ArchiveFile.string('$id/index.html', '<html>$version</html>'));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _Credentials extends GithubCredentialProvider {
  @override
  Future<GithubCredentialSnapshot> currentForRequest() async =>
      GithubCredentialSnapshot.user('synthetic-pat');
}

class _Remote {
  String tag = 'v0.2.38';
  String channel = 'stable';
  String? explicitAsset;
  Uint8List bytes = _skinZip(_id, '0.2.38');
  Uint8List? delivered;
  int metadataStatus = 200;
  String metadataMode = 'ok';
  int apiStatus = 200;
  String transfer = 'mirror';
  final requests = <http.BaseRequest>[];
  Completer<void>? artifactGate;
  final artifactStarted = Completer<void>();

  String get asset => explicitAsset ?? 'streamline.js-$tag.zip';
  String get mirrorUrl =>
      '$mirrorReleaseOrigin/$_repo/releases/download/$tag/$asset';
  String get githubUrl =>
      'https://github.com/$_repo/releases/download/$tag/$asset';

  String metadata() => jsonEncode({
    'repo': _repo,
    'sync_status': metadataMode == 'paused' ? 'paused' : 'ok',
    if (metadataMode != 'missing')
      'last_successful_sync_at': metadataMode == 'stale'
          ? '2026-12-07T07:59:59Z'
          : '2026-12-07T09:05:34Z',
    'channels': [
      {
        'platform': '',
        'channel': channel,
        'status': 'ok',
        'pointer': '$mirrorReleaseOrigin/$_repo/$channel',
        'tag': tag,
        'asset': asset,
        'url': mirrorUrl,
        'sha256': sha256.convert(bytes).toString(),
        'size': bytes.length,
        'published_at': '2026-12-07T09:05:27Z',
        'prerelease': tag.split('+').first.contains('-'),
        'body': '',
      },
    ],
  });

  late final client = MockClient.streaming((request, _) async {
    requests.add(request);
    http.StreamedResponse response(
      List<int> data,
      int status, {
      Map<String, String> headers = const {},
    }) => http.StreamedResponse(
      Stream.value(data),
      status,
      headers: headers,
      contentLength: data.length,
    );
    if (request.url.path.endsWith('/channels.json')) {
      if (metadataMode == 'timeout') {
        throw TimeoutException('synthetic timeout');
      }
      return response(
        utf8.encode(metadataMode == 'invalid' ? '{invalid' : metadata()),
        metadataStatus,
      );
    }
    if (request.url.host == 'api.github.com') {
      if (apiStatus != 200) {
        return response(
          [],
          apiStatus,
          headers: {
            if (apiStatus == 403) 'x-ratelimit-remaining': '0',
            if (apiStatus == 403)
              'x-ratelimit-reset':
                  '${_now.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000}',
          },
        );
      }
      final release = {
        'tag_name': tag,
        'name': tag,
        'published_at': '2026-12-07T09:05:27Z',
        'assets': [
          {
            'name': asset,
            'browser_download_url': githubUrl,
            'size': bytes.length,
          },
        ],
      };
      return response(
        utf8.encode(
          jsonEncode(
            request.url.path.endsWith('/latest') ? release : [release],
          ),
        ),
        200,
      );
    }
    if (request.url == Uri.parse(mirrorUrl)) {
      if (!artifactStarted.isCompleted) artifactStarted.complete();
      if (artifactGate != null) await artifactGate!.future;
      if (transfer == 'fallback' || transfer == 'both-offline') {
        throw http.ClientException('offline');
      }
      if (transfer == 'partial') {
        return http.StreamedResponse(
          Stream<List<int>>.multi((controller) {
            controller.add([1]);
            controller.addError(StateError('connection lost'));
            controller.close();
          }),
          200,
        );
      }
      if (transfer == 'redirect') {
        return response([], 302, headers: {'location': githubUrl});
      }
    } else if (request.url == Uri.parse(githubUrl)) {
      if (transfer == 'both-offline') return response([], 503);
      return response([], 302, headers: {'location': _cdn});
    } else if (request.url.toString() != _cdn) {
      return response([], 404);
    }
    return response(delivered ?? bytes, 200);
  });

  Future<T> run<T>(Future<T> Function() action) =>
      http.runWithClient(action, () => client);
  void advance([String version = '0.2.39']) {
    tag = 'v$version';
    bytes = _skinZip(_id, version);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late Directory skins;
  late _Remote remote;
  var catalogued = false;

  setUp(() {
    catalogued = false;
    root = Directory.systemTemp.createTempSync('mirror-skin-test');
    temp = Directory('${root.path}/tmp')..createSync();
    skins = Directory('${root.path}/skins');
    remote = _Remote();
    rootBundle.evict('skin_sources.json');
    rootBundle.evict('assets/bundled_skins/manifest.json');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = const StringCodec().decodeMessage(message);
          if (key != 'skin_sources.json' &&
              key != 'assets/bundled_skins/manifest.json') {
            return null;
          }
          return ByteData.sublistView(
            Uint8List.fromList(
              utf8.encode(
                jsonEncode(
                  key == 'skin_sources.json' && catalogued
                      ? [
                          {
                            'type': 'github_release',
                            'repo': _repo,
                            'skinId': _id,
                          },
                        ]
                      : <Object>[],
                ),
              ),
            ),
          );
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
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
    rootBundle.evict('skin_sources.json');
    rootBundle.evict('assets/bundled_skins/manifest.json');
    root.deleteSync(recursive: true);
  });

  Future<WebUIStorage> open({
    GithubCredentialProvider? credentials,
    GithubRateLimit? rateLimit,
  }) async {
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    final storage = WebUIStorage(
      settings,
      webUIDir: skins,
      credentials: credentials,
      rateLimit: rateLimit,
      mirrorResolver: MirrorReleaseResolver(
        client: remote.client,
        now: () => _now,
      ),
    );
    await storage.initialize(downloadRemote: false);
    return storage;
  }

  Map<String, String> files() => {
    for (final file in Directory(
      '${skins.path}/$_id',
    ).listSync(recursive: true).whereType<File>())
      file.path.substring(skins.path.length): base64Encode(
        file.readAsBytesSync(),
      ),
  };
  Map<String, dynamic> metadata(WebUIStorage storage) =>
      storage.getSkin(_id)!.reaMetadata!.toStorageJson();
  void expectClean() {
    expect(temp.listSync(), isEmpty);
    expect(
      skins.listSync().whereType<Directory>().map(
        (d) => d.path.split('/').last,
      ),
      [_id],
    );
  }

  Future<void> install(
    WebUIStorage storage, {
    bool beta = false,
    String? asset,
  }) => remote.run(
    () => storage.installFromGitHubRelease(
      _repo,
      includePrerelease: beta,
      assetName: asset,
    ),
  );
  Future<RemoteUpdateReport> update(WebUIStorage storage) =>
      remote.run(storage.checkForSkinUpdates);
  void expectOnlyMirror() => expect(
    remote.requests.map((r) => r.url.host).toSet(),
    {'fast.decentespresso.com'},
  );

  for (final fromCatalogue in [false, true]) {
    test(
      '${fromCatalogue ? 'catalogued' : 'persisted manual'} mirror install updates two tags and survives restart',
      () async {
        catalogued = fromCatalogue;
        var storage = await open();
        if (fromCatalogue) {
          final report = await update(storage);
          expect(report.results.single.status, RemoteUpdateStatus.updated);
        } else {
          await install(storage);
        }
        expect(storage.getSkin(_id)!.isBundled, fromCatalogue);
        expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.38');
        expect(metadata(storage)['releaseAssetName'], isNull);
        remote.advance();
        expect(
          (await update(storage)).results.single.status,
          RemoteUpdateStatus.updated,
        );
        expect(storage.getSkin(_id)!.version, '0.2.39');
        storage = await open();
        expect(metadata(storage)['releaseAssetName'], isNull);
        expect(storage.getSkin(_id)!.isBundled, fromCatalogue);
        remote.advance('0.2.40');
        expect(
          (await update(storage)).results.single.status,
          RemoteUpdateStatus.updated,
        );
        expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.40');
        expect(
          File('${skins.path}/$_id/index.html').readAsStringSync(),
          '<html>0.2.40</html>',
        );
        remote.requests.clear();
        expect(
          (await update(storage)).results.single.status,
          RemoteUpdateStatus.alreadyCurrent,
        );
        expect(remote.requests, hasLength(1));
        expect(remote.requests.single.url.path, '/$_repo/channels.json');
        expectOnlyMirror();
        expectClean();
      },
    );
  }

  test('beta selecting stable preserves beta choice for subsequent prerelease after restart', () async {
    remote.channel = 'beta';
    var storage = await open();
    await install(storage, beta: true);
    expect(metadata(storage)['includePrerelease'], isTrue);
    expect(metadata(storage)['releaseAssetName'], isNull);
    storage = await open();
    remote.advance('0.2.39-beta.1');
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
    );
    expect(metadata(storage)['includePrerelease'], isTrue);
    expect(
      metadata(storage)['sourceUrl'],
      'github_release:$_repo@v0.2.39-beta.1',
    );
    expectOnlyMirror();
  });

  test(
    'custom explicit asset stays direct and persists caller selection',
    () async {
      remote.explicitAsset = 'custom.zip';
      final storage = await open();
      await install(storage, asset: 'custom.zip');
      expect(
        remote.requests.any((r) => r.url.host == 'fast.decentespresso.com'),
        isFalse,
      );
      expect(metadata(storage)['releaseAssetName'], 'custom.zip');
      expect(remote.requests.first.url.host, 'api.github.com');
      expectClean();
    },
  );

  for (final mode in [
    'stale',
    'paused',
    'missing',
    'invalid',
    'http404',
    'http503',
    'timeout',
  ]) {
    test('mirror metadata $mode uses existing GitHub discovery', () async {
      final storage = await open();
      remote.metadataMode = mode;
      if (mode.startsWith('http')) {
        remote.metadataStatus = int.parse(mode.substring(4));
      }
      await install(storage);
      expect(remote.requests.map((r) => r.url.host), [
        'fast.decentespresso.com',
        'api.github.com',
        'github.com',
        'release-assets.githubusercontent.com',
      ]);
      expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.38');
      expectClean();
    });
  }

  test('mirror failure preserves credential-aware GitHub cooldown', () async {
    final storage = await open(
      credentials: _Credentials(),
      rateLimit: GithubRateLimit(now: () => _now),
    );
    remote.metadataMode = 'paused';
    remote.apiStatus = 403;
    await expectLater(install(storage), throwsException);
    await expectLater(install(storage), throwsException);
    expect(
      remote.requests.where((r) => r.url.host == 'api.github.com'),
      hasLength(1),
    );
    expect(
      remote.requests
          .where((r) => r.url.host == 'api.github.com')
          .single
          .headers['authorization'],
      'Bearer synthetic-pat',
    );
    expect(
      remote.requests.where((r) => r.url.host == 'fast.decentespresso.com'),
      hasLength(2),
    );
  });

  test('configured PAT is only on exact API; mirror and CDN never receive credentials', () async {
    final storage = await open(credentials: _Credentials());
    remote.transfer = 'redirect';
    await install(storage);
    remote.metadataMode = 'paused';
    remote.advance();
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
    );
    for (final request in remote.requests) {
      expect(request.headers['user-agent'], startsWith('Decaid/'));
      expect(
        request.headers['authorization'],
        request.url.host == 'api.github.com' ? 'Bearer synthetic-pat' : isNull,
      );
      expect(request.headers['cookie'], isNull);
      expect(request.headers['proxy-authorization'], isNull);
    }
  });

  test(
    'both metadata endpoints unavailable preserve installed bytes and metadata',
    () async {
      var storage = await open();
      await install(storage);
      final before = files();
      final recorded = metadata(storage);
      remote.metadataStatus = 503;
      remote.apiStatus = 503;
      expect(
        (await update(storage)).results.single.status,
        RemoteUpdateStatus.failed,
      );
      expect(files(), before);
      expect(metadata(storage), recorded);
      storage = await open();
      expect(files(), before);
      expect(metadata(storage), recorded);
      expectClean();
    },
  );

  for (final mode in ['invalid archive', 'different manifest ID']) {
    test('mirrored replacement $mode rejects atomically', () async {
      var storage = await open();
      await install(storage);
      final before = files();
      final recorded = metadata(storage);
      remote.advance();
      remote.bytes = mode == 'invalid archive'
          ? Uint8List.fromList(utf8.encode('not a zip'))
          : _skinZip('impostor', '0.2.39');
      expect(
        (await update(storage)).results.single.status,
        RemoteUpdateStatus.failed,
      );
      expect(files(), before);
      expect(metadata(storage), recorded);
      storage = await open();
      expect(files(), before);
      expect(metadata(storage), recorded);
      expectOnlyMirror();
      expectClean();
    });
  }

  for (final route in ['mirror', 'redirect', 'fallback', 'partial']) {
    for (final mismatch in ['digest', 'size']) {
      test(
        '$route $mismatch rejection preserves old installation without unchecked fallback',
        () async {
          var storage = await open();
          await install(storage);
          final before = files();
          final recorded = metadata(storage);
          remote.advance();
          remote.transfer = route;
          remote.delivered = Uint8List.fromList(remote.bytes);
          if (mismatch == 'digest') {
            remote.delivered![0] ^= 1;
          } else {
            remote.delivered = Uint8List.fromList([...remote.bytes, 1]);
          }
          remote.requests.clear();
          final result = (await update(storage)).results.single;
          expect(result.status, RemoteUpdateStatus.failed);
          expect(result.toJson()['error'], contains('integrity'));
          expect(files(), before);
          expect(metadata(storage), recorded);
          expect(
            remote.requests.any((r) => r.url.host == 'api.github.com'),
            isFalse,
          );
          expect(remote.requests.map((r) => r.url), [
            Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
            Uri.parse(remote.mirrorUrl),
            if (route != 'mirror') Uri.parse(remote.githubUrl),
            if (route != 'mirror') Uri.parse(_cdn),
          ]);
          storage = await open();
          expect(files(), before);
          expect(metadata(storage), recorded);
          expectClean();
        },
      );
    }
  }

  test(
    'both immutable artifact endpoints unavailable preserve old installation',
    () async {
      var storage = await open();
      await install(storage);
      final before = files();
      final recorded = metadata(storage);
      remote.advance();
      remote.transfer = 'both-offline';
      remote.requests.clear();
      expect(
        (await update(storage)).results.single.status,
        RemoteUpdateStatus.failed,
      );
      expect(files(), before);
      expect(metadata(storage), recorded);
      expect(remote.requests.map((r) => r.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse(remote.mirrorUrl),
        Uri.parse(remote.githubUrl),
      ]);
      storage = await open();
      expect(metadata(storage), recorded);
      expectClean();
    },
  );

  test('initial mirror integrity rejection never installs or discovers unchecked replacement', () async {
    final storage = await open();
    remote.delivered = Uint8List.fromList(remote.bytes)..[0] ^= 1;
    await expectLater(
      install(storage),
      throwsA(isA<MirrorArtifactIntegrityException>()),
    );
    expect(storage.getSkin(_id), isNull);
    expectOnlyMirror();
    expect(remote.requests, hasLength(2));
    expect(temp.listSync(), isEmpty);
    expect(skins.listSync().whereType<Directory>(), isEmpty);
  });

  test(
    'partial stream failure permits only same immutable checked fallback',
    () async {
      final storage = await open();
      await install(storage);
      remote.advance();
      remote.transfer = 'partial';
      remote.requests.clear();
      expect(
        (await update(storage)).results.single.status,
        RemoteUpdateStatus.updated,
      );
      expect(remote.requests.map((r) => r.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse(remote.mirrorUrl),
        Uri.parse(remote.githubUrl),
        Uri.parse(_cdn),
      ]);
      expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.39');
      expectClean();
    },
  );

  test('concurrent mirror manual installs serialize source and fetch artifact once', () async {
    final storage = await open();
    remote.artifactGate = Completer<void>();
    final first = install(storage);
    await remote.artifactStarted.future;
    final second = install(storage);
    remote.artifactGate!.complete();
    await Future.wait([first, second]);
    expect(
      remote.requests.where((r) => r.url == Uri.parse(remote.mirrorUrl)),
      hasLength(1),
    );
    expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.38');
    expectClean();
  });

  test('concurrent mirror manual install and catalogue update preserve direct cache-hit classification', () async {
    catalogued = true;
    final storage = await open();
    remote.artifactGate = Completer<void>();
    final first = install(storage);
    await remote.artifactStarted.future;
    final report = update(storage);
    remote.artifactGate!.complete();
    await first;
    expect(
      (await report).results.map((r) => r.status),
      [RemoteUpdateStatus.alreadyCurrent, RemoteUpdateStatus.alreadyCurrent],
      reason: 'existing direct cache hits retain manual classification and catalogue/user checks',
    );
    expect(
      remote.requests.where((r) => r.url == Uri.parse(remote.mirrorUrl)),
      hasLength(1),
    );
    expect(
      storage.getSkin(_id)!.isBundled,
      isFalse,
      reason: 'mirror cache hits must preserve existing manual direct-GitHub classification',
    );
    expectClean();
  });
}
