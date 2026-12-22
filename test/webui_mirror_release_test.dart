import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/development_identity.dart';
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
const _accountEmail = 'synthetic.account@example.invalid';
const _accountPassword = 'synthetic-account-password';
const _githubPat = 'synthetic-github-pat';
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

class _CredentialFixture {
  factory _CredentialFixture(_Remote remote) {
    final accountStore = InMemoryCredentialStore();
    final githubStore = InMemoryCredentialStore();
    return _CredentialFixture._(remote, accountStore, githubStore);
  }

  _CredentialFixture._(this.remote, this.accountStore, this.githubStore)
    : account = DecentAccountService(
        httpClient: remote.client,
        credentialStore: accountStore,
      ),
      github = GithubCredentialProvider(store: githubStore);

  final _Remote remote;
  final InMemoryCredentialStore accountStore;
  final InMemoryCredentialStore githubStore;
  final DecentAccountService account;
  final GithubCredentialProvider github;

  Future<void> seed() async {
    await accountStore.write(key: 'email', value: _accountEmail);
    await accountStore.write(key: 'password', value: _accountPassword);
    await githubStore.write(
      key: GithubCredentialProvider.storageKey,
      value: _githubPat,
    );
    await github.load();
  }
}

final class _CapturedRequest {
  _CapturedRequest({
    required this.method,
    required this.url,
    required Map<String, String> headers,
    required List<int> bodyBytes,
  }) : headers = Map.unmodifiable({
         for (final entry in headers.entries)
           entry.key.toLowerCase(): entry.value,
       }),
       bodyBytes = List.unmodifiable(bodyBytes);

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int> bodyBytes;
}

class _Remote {
  String tag = 'v0.2.38';
  String channel = 'stable';
  String? explicitAsset;
  String? customAsset;
  Uint8List bytes = _skinZip(_id, '0.2.38');
  String? alternateTag;
  Uint8List? alternateBytes;
  bool bothChannels = false;
  Uint8List? customBytes;
  Uint8List? delivered;
  Uint8List? cdnBytes;
  int metadataStatus = 200;
  String metadataMode = 'ok';
  int apiStatus = 200;
  String transfer = 'mirror';
  final requests = <_CapturedRequest>[];
  Completer<void>? artifactGate;
  Completer<void>? gatedArtifactStarted;
  final artifactStarted = Completer<void>();

  String get canonicalAsset => 'streamline.js-$tag.zip';
  String get asset => explicitAsset ?? canonicalAsset;
  String get mirrorUrl =>
      '$mirrorReleaseOrigin/$_repo/releases/download/$tag/$canonicalAsset';
  String get githubUrl =>
      'https://github.com/$_repo/releases/download/$tag/$asset';
  String get canonicalGithubUrl =>
      'https://github.com/$_repo/releases/download/$tag/$canonicalAsset';
  String get customGithubUrl =>
      'https://github.com/$_repo/releases/download/$tag/${customAsset ?? explicitAsset}';
  String? get availableCustomAsset => customAsset ?? explicitAsset;

  Map<String, dynamic> channelEntry(
    String selectedChannel,
    String selectedTag,
    Uint8List selectedBytes,
  ) {
    final selectedAsset = 'streamline.js-$selectedTag.zip';
    final selectedUrl =
        '$mirrorReleaseOrigin/$_repo/releases/download/$selectedTag/$selectedAsset';
    return {
      'platform': '',
      'channel': selectedChannel,
      'status': 'ok',
      'pointer': '$mirrorReleaseOrigin/$_repo/$selectedChannel',
      'tag': selectedTag,
      'asset': selectedAsset,
      'url': selectedUrl,
      'sha256': sha256.convert(selectedBytes).toString(),
      'size': selectedBytes.length,
      'published_at': '2026-12-07T09:05:27Z',
      'prerelease': selectedTag.split('+').first.contains('-'),
      'body': '',
    };
  }

  String metadata() => jsonEncode({
    'repo': _repo,
    'sync_status': metadataMode == 'paused' ? 'paused' : 'ok',
    if (metadataMode != 'missing')
      'last_successful_sync_at': metadataMode == 'stale'
          ? '2026-12-07T07:59:59Z'
          : '2026-12-07T09:05:34Z',
    'channels': bothChannels
        ? [
            channelEntry('stable', tag, bytes),
            channelEntry('beta', alternateTag ?? tag, alternateBytes ?? bytes),
          ]
        : [channelEntry(channel, tag, bytes)],
  });

  late final client = MockClient.streaming((request, bodyStream) async {
    final bodyBytes = await bodyStream.toBytes();
    requests.add(
      _CapturedRequest(
        method: request.method,
        url: request.url,
        headers: request.headers,
        bodyBytes: bodyBytes,
      ),
    );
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
    if (request.url.origin == 'https://decentespresso.com') {
      if (request.url.path == '/support/api/login_test') {
        return response(utf8.encode('1'), 200);
      }
      if (request.url.path == '/support/api/sn') return response([], 200);
      return response([], 404);
    }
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
            'name': canonicalAsset,
            'browser_download_url': canonicalGithubUrl,
            'size': bytes.length,
          },
          if (availableCustomAsset != null)
            {
              'name': availableCustomAsset,
              'browser_download_url': customGithubUrl,
              'size': (customBytes ?? bytes).length,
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
    final canonicalMirrorUrls = <Uri>{
      Uri.parse(mirrorUrl),
      if (alternateTag != null)
        Uri.parse(
          '$mirrorReleaseOrigin/$_repo/releases/download/$alternateTag/streamline.js-$alternateTag.zip',
        ),
    };
    final githubArtifactUrls = <Uri>{
      Uri.parse(canonicalGithubUrl),
      if (availableCustomAsset != null) Uri.parse(customGithubUrl),
      if (alternateTag != null)
        Uri.parse(
          'https://github.com/$_repo/releases/download/$alternateTag/streamline.js-$alternateTag.zip',
        ),
    };
    final isMirrorArtifact = canonicalMirrorUrls.contains(request.url);
    final isGithubArtifact = githubArtifactUrls.contains(request.url);
    if (isMirrorArtifact) {
      cdnBytes =
          alternateTag != null && request.url.path.contains('/$alternateTag/')
          ? (alternateBytes ?? bytes)
          : bytes;
      if (!artifactStarted.isCompleted) artifactStarted.complete();
      gatedArtifactStarted?.complete();
      gatedArtifactStarted = null;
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
        return response(
          [],
          302,
          headers: {
            'location': Uri.https('github.com', request.url.path).toString(),
          },
        );
      }
    } else if (isGithubArtifact) {
      cdnBytes =
          alternateTag != null && request.url.path.contains('/$alternateTag/')
          ? (alternateBytes ?? bytes)
          : availableCustomAsset != null &&
                request.url.path.endsWith('/$availableCustomAsset')
          ? (customBytes ?? bytes)
          : bytes;
      if (transfer == 'both-offline') return response([], 503);
      return response([], 302, headers: {'location': _cdn});
    } else if (request.url.toString() != _cdn) {
      return response([], 404);
    }
    final selectedBytes =
        alternateTag != null && request.url.path.contains('/$alternateTag/')
        ? (alternateBytes ?? bytes)
        : availableCustomAsset != null &&
              request.url.path.endsWith('/$availableCustomAsset')
        ? (customBytes ?? bytes)
        : bytes;
    return response(delivered ?? cdnBytes ?? selectedBytes, 200);
  });

  Future<T> run<T>(Future<T> Function() action) => HttpOverrides.runZoned(
    () => withClock(
      Clock.fixed(_now),
      () => http.runWithClient(action, () => client),
    ),
    createHttpClient: (_) => throw StateError('unexpected live network'),
  );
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
  late String installedId;
  var catalogued = false;

  setUp(() {
    catalogued = false;
    installedId = _id;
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
  }) => remote.run(() async {
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    final storage = WebUIStorage(
      settings,
      webUIDir: skins,
      credentials: credentials,
      rateLimit: rateLimit,
    );
    await storage.initialize(downloadRemote: false);
    return storage;
  });

  Map<String, String> files() => {
    for (final file in Directory(
      '${skins.path}/$installedId',
    ).listSync(recursive: true).whereType<File>())
      if (file.path.substring(skins.path.length) !=
          '/$installedId/$skinHostInstallationMarkerFileName')
        file.path.substring(skins.path.length): base64Encode(
          file.readAsBytesSync(),
        ),
  };
  String? hostMarkerId() {
    final marker = File(
      '${skins.path}/$installedId/$skinHostInstallationMarkerFileName',
    );
    if (!marker.existsSync()) return null;
    return marker.readAsStringSync().trim();
  }

  Map<String, dynamic> metadata(WebUIStorage storage) =>
      storage.getSkin(installedId)!.reaMetadata!.toStorageJson();
  void expectClean() {
    expect(temp.listSync(), isEmpty);
    expect(
      skins.listSync().whereType<Directory>().map(
        (d) => d.path.split('/').last,
      ),
      [installedId],
    );
  }

  Future<void> install(
    WebUIStorage storage, {
    bool beta = false,
    String? asset,
  }) async {
    await remote.run(
      () => storage.installFromGitHubRelease(
        _repo,
        includePrerelease: beta,
        assetName: asset,
      ),
    );
    installedId = storage.installedSkins.single.id;
  }

  Future<RemoteUpdateReport> update(WebUIStorage storage) async {
    final report = await remote.run(storage.checkForSkinUpdates);
    if (storage.installedSkins.isNotEmpty) {
      installedId = storage.installedSkins.single.id;
    }
    return report;
  }

  void expectOnlyMirror() => expect(
    remote.requests.map((r) => r.url.host).toSet(),
    {'fast.decentespresso.com'},
  );

  final loginUrl = 'https://decentespresso.com/support/api/login_test';
  final machinesUrl =
      'https://decentespresso.com/support/api/sn?onlyespressomachines=1&withskus=1';
  final githubApiUrl = 'https://api.github.com/repos/$_repo/releases/latest';
  final allowedHosts = {
    'decentespresso.com',
    'fast.decentespresso.com',
    'api.github.com',
    'github.com',
    'release-assets.githubusercontent.com',
  };
  final canaries = {
    _accountEmail,
    _accountPassword,
    _githubPat,
    Uri.encodeComponent(_accountEmail),
    Uri.encodeComponent(_accountPassword),
    Uri.encodeComponent(_githubPat),
    base64Encode(utf8.encode('$_accountEmail:$_accountPassword')),
    base64Encode(utf8.encode(_githubPat)),
  };

  void expectSafeRequests(List<_CapturedRequest> captured) {
    for (final request in captured) {
      final uri = request.url;
      final headers = {
        for (final entry in request.headers.entries)
          entry.key.toLowerCase(): entry.value,
      };
      final uriString = uri.toString();
      final String? expectedAuthorization;
      if (uriString == loginUrl) {
        expectedAuthorization =
            'Basic ${base64Encode(utf8.encode('$_accountEmail:$_accountPassword'))}';
      } else if (uriString == machinesUrl) {
        expectedAuthorization =
            'Basic ${base64Encode(utf8.encode('$_accountEmail:$_accountPassword'))}';
      } else if (uriString == githubApiUrl) {
        expectedAuthorization = 'Bearer $_githubPat';
      } else {
        expectedAuthorization = null;
      }
      final bodyBytes = request.bodyBytes;
      expect(
        allowedHosts,
        contains(uri.host),
        reason: 'unexpected forbidden-host send: $uriString',
      );
      expect(uri.scheme, 'https');
      expect(uri.port, 443);
      expect(uri.userInfo, isEmpty);
      if (uri.host != 'decentespresso.com') {
        expect(
          headers['user-agent'],
          'Decaid/${BuildInfo.version}',
          reason:
              'every mirror, API, redirect, and CDN hop needs the Decaid UA',
        );
      }
      expect(request.method, 'GET');
      expect(bodyBytes, isEmpty);
      if (uri.host == 'decentespresso.com') {
        expect(
          {loginUrl, machinesUrl},
          contains(uriString),
          reason: 'account auth send used an unexpected URL',
        );
      }
      if (uri.host == 'api.github.com') {
        expect(
          uriString,
          githubApiUrl,
          reason: 'GitHub API auth send used an unexpected URL',
        );
      }
      if (expectedAuthorization == null) {
        expect(
          headers['authorization'],
          isNull,
          reason: 'simulated leak must not reach mirror or artifact request',
        );
      } else {
        expect(
          headers['authorization'],
          expectedAuthorization,
          reason: uriString == githubApiUrl
              ? 'GitHub API auth send must use the exact PAT'
              : 'account auth send must use the exact account credential',
        );
      }
      expect(headers['cookie'], isNull);
      expect(headers['proxy-authorization'], isNull);
      final inspected = [
        uriString,
        uri.userInfo,
        utf8.decode(bodyBytes, allowMalformed: true),
        for (final entry in headers.entries)
          if (!(entry.key == 'authorization' &&
              entry.value == expectedAuthorization))
            entry.value,
      ].join('\\n');
      for (final canary in canaries) {
        expect(
          inspected,
          isNot(contains(canary)),
          reason: 'simulated leak marker: $canary in $uriString',
        );
      }
    }
  }

  Future<void> accountPositive(_CredentialFixture fixture) async {
    await remote.run(fixture.seed);
    await remote.run(() async {
      await fixture.account.initialize();
      await fixture.account.accountReady;
      expect(
        await fixture.account.isLoggedIn(),
        isTrue,
        reason: 'account initialize must authenticate stored credentials',
      );
    });
    final captured = List<_CapturedRequest>.of(remote.requests);
    expect(captured.map((request) => request.url.toString()), [
      loginUrl,
      machinesUrl,
    ], reason: 'account auth send must be observed in the shared fixture');
    expectSafeRequests(captured);
  }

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
        expect(storage.getSkin(installedId)!.isBundled, fromCatalogue);
        expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.38');
        expect(metadata(storage)['releaseAssetName'], isNull);
        remote.advance();
        expect(
          (await update(storage)).results.single.status,
          RemoteUpdateStatus.updated,
        );
        expect(storage.getSkin(installedId)!.version, '0.2.39');
        storage = await open();
        expect(metadata(storage)['releaseAssetName'], isNull);
        expect(storage.getSkin(installedId)!.isBundled, fromCatalogue);
        remote.advance('0.2.40');
        expect(
          (await update(storage)).results.single.status,
          RemoteUpdateStatus.updated,
        );
        expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.40');
        expect(
          File('${skins.path}/$installedId/index.html').readAsStringSync(),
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

  test('explicit beta preference survives same-tag mirror selection and later prerelease', () async {
    remote.bothChannels = true;
    var storage = await open();
    await install(storage);
    expect(metadata(storage)['includePrerelease'], isFalse);
    final installedAt = metadata(storage)['installedAt'];

    remote.requests.clear();
    await install(storage, beta: true);
    expect(
      remote.requests.map((request) => request.url),
      [Uri.parse('https://fast.decentespresso.com/$_repo/channels.json')],
      reason: 'same-package channel preference must update metadata without downloading',
    );
    storage = await open();
    expect(
      metadata(storage)['includePrerelease'],
      isTrue,
      reason: 'same-tag beta selection must be persisted, not treated as a cache hit',
    );
    expect(metadata(storage)['installedAt'], installedAt);
    remote.alternateTag = 'v0.2.39-beta.1';
    remote.alternateBytes = _skinZip(_id, '0.2.39-beta.1');
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
      reason: 'persisted beta preference must select the beta mirror channel',
    );
    expect(metadata(storage)['includePrerelease'], isTrue);
    expect(
      metadata(storage)['sourceUrl'],
      'github_release:$_repo@v0.2.39-beta.1',
    );
    expect(storage.getSkin(installedId)!.version, '0.2.39-beta.1');
    expectOnlyMirror();
  });

  test(
    'explicit stable preference survives reopen and does not opt into beta',
    () async {
      remote.bothChannels = true;
      remote.channel = 'beta';
      var storage = await open();
      await install(storage, beta: true);
      final installedAt = metadata(storage)['installedAt'];
      remote.requests.clear();
      await install(storage);
      expect(
        remote.requests.map((request) => request.url),
        [Uri.parse('https://fast.decentespresso.com/$_repo/channels.json')],
        reason: 'same-package stable preference must update metadata without downloading',
      );
      storage = await open();
      expect(metadata(storage)['includePrerelease'], isFalse);
      expect(metadata(storage)['installedAt'], installedAt);
      remote.alternateTag = 'v0.2.39-beta.1';
      remote.alternateBytes = _skinZip(_id, '0.2.39-beta.1');
      expect(
        (await update(storage)).results.single.status,
        RemoteUpdateStatus.alreadyCurrent,
        reason: 'stable preference must remain stable when beta advances',
      );
      expect(metadata(storage)['includePrerelease'], isFalse);
      expectOnlyMirror();
    },
  );

  test(
    'canonical mirror asset replaces a different custom asset at the same tag',
    () async {
      remote.explicitAsset = 'custom.zip';
      remote.customBytes = _skinZip(_id, 'custom');
      var storage = await open();
      await install(storage, asset: 'custom.zip');
      expect(
        remote.requests.map((request) => request.url),
        [
          Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
          Uri.parse(
            'https://github.com/$_repo/releases/download/v0.2.38/custom.zip',
          ),
          Uri.parse(_cdn),
        ],
        reason:
            'custom selection must use its exact direct GitHub artifact path',
      );
      expect(metadata(storage)['releaseAssetName'], 'custom.zip');
      expect(storage.getSkin(installedId)!.version, 'custom');

      remote.explicitAsset = null;
      remote.customBytes = null;
      remote.requests.clear();
      storage = await open();
      await install(storage, asset: 'streamline.js-v0.2.38.zip');
      expect(
        File('${skins.path}/$installedId/index.html').readAsStringSync(),
        '<html>0.2.38</html>',
        reason: 'canonical selection must replace custom same-tag bytes',
      );
      expect(
        metadata(storage)['releaseAssetName'],
        'streamline.js-v0.2.38.zip',
        reason: 'explicit canonical asset selection must be persisted',
      );
      expect(
        remote.requests.any((r) => r.url == Uri.parse(remote.mirrorUrl)),
        isTrue,
      );
      expectOnlyMirror();
      expectClean();
    },
  );

  test('resetting an explicit canonical asset to default persists null and follows future canonical tags', () async {
    var storage = await open();
    await install(storage, asset: 'streamline.js-v0.2.38.zip');
    expect(metadata(storage)['releaseAssetName'], 'streamline.js-v0.2.38.zip');

    remote.requests.clear();
    storage = await open();
    await install(storage);
    expect(remote.requests.map((request) => request.url), [
      Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
    ]);
    storage = await open();
    expect(metadata(storage)['releaseAssetName'], isNull);

    remote.advance('0.2.39');
    remote.requests.clear();
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
    );
    expect(metadata(storage)['releaseAssetName'], isNull);
    expect(storage.getSkin(installedId)!.version, '0.2.39');
    expect(remote.requests.map((request) => request.url), [
      Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
      Uri.parse(remote.mirrorUrl),
    ]);
  });

  test(
    'shipped default preserves a manually installed explicit canonical package',
    () async {
      var storage = await open();
      await install(storage, asset: 'streamline.js-v0.2.38.zip');
      expect(storage.getSkin(installedId)!.isBundled, isFalse);
      final recorded = metadata(storage);
      final installedAt = recorded['installedAt'];
      expect(recorded['releaseAssetName'], 'streamline.js-v0.2.38.zip');

      catalogued = true;
      rootBundle.evict('skin_sources.json');
      remote.requests.clear();
      storage = await open();
      final report = await update(storage);
      expect(report.results.map((result) => result.status), [
        RemoteUpdateStatus.alreadyCurrent,
        RemoteUpdateStatus.alreadyCurrent,
      ]);
      expect(remote.requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
      ]);
      storage = await open();
      expect(storage.getSkin(installedId)!.isBundled, isFalse);
      final current = metadata(storage);
      for (final key in [
        'skinId',
        'sourceUrl',
        'lastModified',
        'etag',
        'commitHash',
        'releaseAssetName',
        'includePrerelease',
        'installedAt',
        'installedVersion',
      ]) {
        expect(
          current[key],
          recorded[key],
          reason: 'metadata field $key changed',
        );
      }
      expect(current['installedAt'], installedAt);
      expect(current['releaseAssetName'], 'streamline.js-v0.2.38.zip');
      expect(
        report.results.map((result) => result.item),
        [_repo, installedId],
        reason: 'the shipped catalogue and user path must both retain the existing skin',
      );
    },
  );

  test('shipped default preserves a different manual custom package at the same tag', () async {
    remote.explicitAsset = 'custom.zip';
    remote.customAsset = 'custom.zip';
    remote.customBytes = _skinZip(_id, 'custom');
    var storage = await open();
    await install(storage, asset: 'custom.zip');
    final customFiles = files();
    expect(remote.requests.map((request) => request.url), [
      Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
      Uri.parse(
        'https://github.com/$_repo/releases/download/v0.2.38/custom.zip',
      ),
      Uri.parse(_cdn),
    ]);
    expect(
      File('${skins.path}/$installedId/index.html').readAsStringSync(),
      '<html>custom</html>',
    );
    expect(metadata(storage)['releaseAssetName'], 'custom.zip');
    expect(storage.getSkin(installedId)!.isBundled, isFalse);

    storage = await open();
    expect(
      File('${skins.path}/$installedId/index.html').readAsStringSync(),
      '<html>custom</html>',
    );
    expect(metadata(storage)['releaseAssetName'], 'custom.zip');
    expect(storage.getSkin(installedId)!.isBundled, isFalse);

    remote.explicitAsset = null;
    remote.customBytes = null;
    catalogued = true;
    rootBundle.evict('skin_sources.json');
    remote.requests.clear();
    storage = await open();
    final report = await update(storage);

    expect(report.results.map((result) => result.status), [
      RemoteUpdateStatus.alreadyCurrent,
      RemoteUpdateStatus.alreadyCurrent,
    ]);
    expect(files(), customFiles);
    expect(metadata(storage)['releaseAssetName'], 'custom.zip');
    expect(storage.getSkin(installedId)!.isBundled, isFalse);
    expect(
      remote.requests.map((request) => request.url),
      [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
      ],
      reason: 'catalogue metadata and direct custom user discovery must not fetch an artifact',
    );
    storage = await open();
    expect(
      File('${skins.path}/$installedId/index.html').readAsStringSync(),
      '<html>custom</html>',
    );
    expect(storage.getSkin(installedId)!.isBundled, isFalse);
    expectClean();
  });

  test(
    'queued user mirror check refreshes current selection after manual reset',
    () async {
      var storage = await open();
      await install(storage, asset: 'streamline.js-v0.2.38.zip');
      remote.requests.clear();
      remote.advance('0.2.39');
      remote.artifactGate = Completer<void>();
      remote.gatedArtifactStarted = Completer<void>();
      final manualReset = install(storage);
      await remote.gatedArtifactStarted!.future;

      final queuedUpdate = update(storage);
      remote.artifactGate!.complete();
      await manualReset;
      final report = await queuedUpdate;

      expect(report.results.single.status, RemoteUpdateStatus.alreadyCurrent);
      expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.39');
      expect(metadata(storage)['releaseAssetName'], isNull);
      expect(storage.getSkin(installedId)!.version, '0.2.39');
      expect(
        remote.requests.map((request) => request.url),
        [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          Uri.parse(remote.mirrorUrl),
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        ],
        reason: 'queued user checks must use refreshed metadata and avoid a redundant same-tag fetch',
      );
      expectClean();
    },
  );

  test('catalogue check keeps explicit channel preference on an equivalent package', () async {
    remote.bothChannels = true;
    catalogued = true;
    var storage = await open();
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
    );
    final installedAt = metadata(storage)['installedAt'];

    remote.requests.clear();
    await install(storage, beta: true);
    expect(remote.requests.map((request) => request.url), [
      Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
    ]);
    storage = await open();
    expect(metadata(storage)['includePrerelease'], isTrue);

    remote.requests.clear();
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.alreadyCurrent,
    );
    expect(remote.requests.map((request) => request.url), [
      Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
    ]);
    expect(metadata(storage)['includePrerelease'], isTrue);
    expect(metadata(storage)['installedAt'], installedAt);
  });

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
    final githubStore = InMemoryCredentialStore();
    await githubStore.write(
      key: GithubCredentialProvider.storageKey,
      value: _githubPat,
    );
    final githubCredentials = GithubCredentialProvider(store: githubStore);
    await githubCredentials.load();
    final storage = await open(
      credentials: githubCredentials,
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
      'Bearer $_githubPat',
    );
    expect(
      remote.requests.where((r) => r.url.host == 'fast.decentespresso.com'),
      hasLength(2),
    );
  });

  test('configured account and PAT stay on their exact auth origins', () async {
    final fixture = _CredentialFixture(remote);
    await accountPositive(fixture);
    remote.requests.clear();

    final storage = await open(credentials: fixture.github);
    remote.transfer = 'redirect';
    await install(storage);
    final installRequests = List<_CapturedRequest>.of(remote.requests);
    expect(installRequests.map((request) => request.url.toString()), [
      'https://fast.decentespresso.com/$_repo/channels.json',
      'https://fast.decentespresso.com/$_repo/releases/download/v0.2.38/streamline.js-v0.2.38.zip',
      'https://github.com/$_repo/releases/download/v0.2.38/streamline.js-v0.2.38.zip',
      _cdn,
    ], reason: 'redirect install must retain the exact ordered artifact hops');
    expectSafeRequests(installRequests);
    expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.38');
    expect(storage.getSkin(installedId)!.version, '0.2.38');
    final firstIdentity = storage.publicationInstallationIdForPath(
      '${skins.path}/$installedId',
    );
    expect(firstIdentity, isNotNull);
    expect(firstIdentity, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
    expect(hostMarkerId(), firstIdentity);
    expect(
      File('${skins.path}/$installedId/index.html').readAsStringSync(),
      '<html>0.2.38</html>',
    );
    expect(files(), {
      '/$installedId/index.html': base64Encode(
        utf8.encode('<html>0.2.38</html>'),
      ),
      '/$installedId/skin-manifest.json': base64Encode(
        utf8.encode('{"id":"$_id","name":"$_id","version":"0.2.38"}'),
      ),
    });

    remote.requests.clear();
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.alreadyCurrent,
    );
    final currentRequests = List<_CapturedRequest>.of(remote.requests);
    expect(currentRequests.map((request) => request.url.toString()), [
      'https://fast.decentespresso.com/$_repo/channels.json',
    ], reason: 'already-current must make one mirror metadata request');
    expectSafeRequests(currentRequests);

    remote.requests.clear();
    remote.advance();
    remote.transfer = 'fallback';
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
    );
    final updateRequests = List<_CapturedRequest>.of(remote.requests);
    expect(
      updateRequests.map((request) => request.url.toString()),
      [
        'https://fast.decentespresso.com/$_repo/channels.json',
        'https://fast.decentespresso.com/$_repo/releases/download/v0.2.39/streamline.js-v0.2.39.zip',
        'https://github.com/$_repo/releases/download/v0.2.39/streamline.js-v0.2.39.zip',
        _cdn,
      ],
      reason: 'verified update must fail mirror transport then use immutable GitHub/CDN hops',
    );
    expectSafeRequests(updateRequests);
    expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.39');
    expect(storage.getSkin(installedId)!.version, '0.2.39');
    final secondIdentity = storage.publicationInstallationIdForPath(
      '${skins.path}/$installedId',
    );
    expect(secondIdentity, isNotNull);
    expect(secondIdentity, isNot(firstIdentity));
    expect(hostMarkerId(), secondIdentity);
    expect(
      File('${skins.path}/$installedId/index.html').readAsStringSync(),
      '<html>0.2.39</html>',
    );
    expect(files(), {
      '/$installedId/index.html': base64Encode(
        utf8.encode('<html>0.2.39</html>'),
      ),
      '/$installedId/skin-manifest.json': base64Encode(
        utf8.encode('{"id":"$_id","name":"$_id","version":"0.2.39"}'),
      ),
    });

    remote.requests.clear();
    remote.advance('0.2.40');
    remote.metadataMode = 'paused';
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.updated,
    );
    final pausedRequests = List<_CapturedRequest>.of(remote.requests);
    expect(
      pausedRequests.map((request) => request.url.toString()),
      [
        'https://fast.decentespresso.com/$_repo/channels.json',
        githubApiUrl,
        'https://github.com/$_repo/releases/download/v0.2.40/streamline.js-v0.2.40.zip',
        _cdn,
      ],
      reason: 'paused mirror must hand off through authenticated GitHub metadata then ZIP/CDN',
    );
    expectSafeRequests(pausedRequests);
    expect(metadata(storage)['sourceUrl'], 'github_release:$_repo@v0.2.40');
    expect(storage.getSkin(installedId)!.version, '0.2.40');
    final thirdIdentity = storage.publicationInstallationIdForPath(
      '${skins.path}/$installedId',
    );
    expect(thirdIdentity, isNotNull);
    expect(thirdIdentity, isNot(secondIdentity));
    expect(hostMarkerId(), thirdIdentity);
    expect(
      File('${skins.path}/$installedId/index.html').readAsStringSync(),
      '<html>0.2.40</html>',
    );
    expect(files(), {
      '/$installedId/index.html': base64Encode(
        utf8.encode('<html>0.2.40</html>'),
      ),
      '/$installedId/skin-manifest.json': base64Encode(
        utf8.encode('{"id":"$_id","name":"$_id","version":"0.2.40"}'),
      ),
    });
  });

  test('co-present account and PAT failure preserves installed bytes and metadata', () async {
    final fixture = _CredentialFixture(remote);
    await accountPositive(fixture);
    remote.requests.clear();
    var storage = await open(credentials: fixture.github);
    await install(storage);
    final installRequests = List<_CapturedRequest>.of(remote.requests);
    expect(installRequests.map((request) => request.url.toString()), [
      'https://fast.decentespresso.com/$_repo/channels.json',
      'https://fast.decentespresso.com/$_repo/releases/download/v0.2.38/streamline.js-v0.2.38.zip',
    ], reason: 'rollback setup must use mirror metadata and artifact only');
    expectSafeRequests(installRequests);
    final before = files();
    final beforeIdentity = storage.publicationInstallationIdForPath(
      '${skins.path}/$installedId',
    );
    expect(beforeIdentity, isNotNull);
    expect(hostMarkerId(), beforeIdentity);
    final recorded = metadata(storage);
    remote.requests.clear();
    remote.metadataMode = 'paused';
    remote.apiStatus = 503;
    expect(
      (await update(storage)).results.single.status,
      RemoteUpdateStatus.failed,
    );
    final failureRequests = List<_CapturedRequest>.of(remote.requests);
    expect(failureRequests.map((request) => request.url.toString()), [
      'https://fast.decentespresso.com/$_repo/channels.json',
      githubApiUrl,
    ], reason: 'fallback failure must not send an artifact request');
    expectSafeRequests(failureRequests);
    expect(files(), before);
    expect(hostMarkerId(), beforeIdentity);
    expect(metadata(storage), recorded);
    remote.requests.clear();
    storage = await open(credentials: fixture.github);
    expect(
      remote.requests,
      isEmpty,
      reason: 'rollback reopen must not perform HTTP requests',
    );
    expect(files(), before);
    expect(
      storage.publicationInstallationIdForPath('${skins.path}/$installedId'),
      beforeIdentity,
    );
    expect(hostMarkerId(), beforeIdentity);
    expect(metadata(storage), recorded);
    expectClean();
  });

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
    expect(storage.getSkin(installedId), isNull);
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
      storage.getSkin(installedId)!.isBundled,
      isFalse,
      reason: 'mirror cache hits must preserve existing manual direct-GitHub classification',
    );
    expectClean();
  });
}
