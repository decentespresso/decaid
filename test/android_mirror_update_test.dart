import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/services/account/credential_store.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/services/apk_installer.dart';
import 'package:reaprime/src/services/app_update_state.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/mirror_release_resolver.dart';
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/services/update_check_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import 'helpers/mock_settings_service.dart';

final _now = DateTime.parse('2026-12-07T10:00:00Z');
const _repo = 'decentespresso/decaid';
const _platform = 'android';
final _payloadA = List<int>.generate(1536, (index) => (index * 3) & 0xff);
final _payloadB = List<int>.generate(1536, (index) => (index * 5 + 1) & 0xff);
final _cdn = Uri.parse(
  'https://release-assets.githubusercontent.com/download?sig=synthetic',
);

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

String _assetFor(String tag) => 'decaid-android-$tag.apk';

Uri _mirrorUrl(String tag) => Uri.parse(
  '$mirrorReleaseOrigin/$_repo/releases/download/$tag/${_assetFor(tag)}',
);

Uri _githubUrl(String tag) => Uri.parse(
  'https://github.com/$_repo/releases/download/$tag/${_assetFor(tag)}',
);

String _mirrorPathFor(Directory dir, List<int> bytes) =>
    '${dir.path}/mirror_update_${_sha(bytes)}.apk';

MirrorReleaseDescriptor _forgedDescriptor({
  required String tag,
  required List<int> bytes,
  Uri? mirrorUrl,
}) {
  final asset = _assetFor(tag);
  return MirrorReleaseDescriptor(
    repository: _repo,
    sourceKind: 'app release',
    platform: _platform,
    channel: 'stable',
    tag: tag,
    asset: asset,
    mirrorUrl:
        mirrorUrl ??
        Uri.parse('$mirrorReleaseOrigin/$_repo/releases/download/$tag/$asset'),
    githubUrl: Uri.parse(
      'https://github.com/$_repo/releases/download/$tag/$asset',
    ),
    pointerUrl: Uri.parse('$mirrorReleaseOrigin/$_repo/$_platform/stable'),
    sha256: _sha(bytes),
    size: bytes.length,
    publishedAt: _now,
    prerelease: false,
    body: 'notes',
    reconciledAt: _now,
  );
}

Map<String, Object?> _entry({
  required String channel,
  required String tag,
  required List<int> bytes,
  String status = 'ok',
  String body = 'mirror notes',
  String? asset,
  String? sha256,
  int? size,
  String? url,
  String? pointer,
}) {
  final resolvedAsset = asset ?? _assetFor(tag);
  return {
    'platform': _platform,
    'channel': channel,
    'pointer': pointer ?? '$mirrorReleaseOrigin/$_repo/$_platform/$channel',
    'status': status,
    'tag': tag,
    'asset': resolvedAsset,
    'url':
        url ??
        '$mirrorReleaseOrigin/$_repo/releases/download/$tag/$resolvedAsset',
    'sha256': sha256 ?? _sha(bytes),
    'size': size ?? bytes.length,
    'published_at': '2026-12-07T09:05:27Z',
    'prerelease': tag.split('+').first.contains('-'),
    'body': body,
  };
}

String _metadata(
  List<Map<String, Object?>> entries, {
  dynamic syncStatus = 'ok',
  dynamic reconciledAt = '2026-12-07T09:05:34Z',
}) => jsonEncode({
  'repo': _repo,
  'last_successful_sync_at': reconciledAt,
  'sync_status': syncStatus,
  'channels': entries,
});

String _githubReleasesJson({
  String tag = 'v0.9.5',
  String url = 'https://example.com/decent-android-0.9.5.apk',
  String body = 'github notes',
  bool prerelease = false,
}) => jsonEncode([
  {
    'tag_name': tag,
    'prerelease': prerelease,
    'body': body,
    'assets': [
      {'name': 'decent-android-0.9.5.apk', 'browser_download_url': url},
    ],
  },
]);

http.StreamedResponse _bytesResponse(
  List<int> bytes, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.StreamedResponse(
  Stream.value(bytes),
  status,
  headers: headers,
  contentLength: bytes.length,
);

http.StreamedResponse _textResponse(
  String text, {
  int status = 200,
  Map<String, String> headers = const {},
}) {
  final bytes = utf8.encode(text);
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    headers: headers,
    contentLength: bytes.length,
  );
}

MirrorReleaseResolver _fixtureResolver(http.Client client) =>
    MirrorReleaseResolver(client: client, now: () => _now);

AndroidUpdater _updater(
  http.Client client,
  MirrorReleaseResolver resolver, {
  ApkInstaller? apkInstaller,
  bool platformIsAndroid = true,
}) => AndroidUpdater(
  owner: 'decentespresso',
  repo: 'decaid',
  httpClient: client,
  apkInstaller: apkInstaller,
  platformIsAndroid: platformIsAndroid,
  mirrorResolver: resolver,
  now: () => _now,
);

class _FakePathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePathProvider(this.tempPath);

  final String tempPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;
}

class _GatedReadFile implements File {
  _GatedReadFile(this._delegate, this._openRead);

  final File _delegate;
  final Stream<List<int>> Function(File delegate) _openRead;
  int reads = 0;

  @override
  String get path => _delegate.path;

  @override
  Future<FileStat> stat() => _delegate.stat();

  @override
  Future<bool> exists() => _delegate.exists();

  @override
  Future<File> delete({bool recursive = false}) async {
    await _delegate.delete(recursive: recursive);
    return this;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _delegate.open(mode: mode);

  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    reads++;
    return _openRead(_delegate);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

class _GatedStatFile implements File {
  _GatedStatFile(this._delegate, this._staleStat, this._entered, this._gate);

  final File _delegate;
  final FileStat _staleStat;
  final Completer<void> _entered;
  final Completer<void> _gate;
  int statCalls = 0;

  @override
  String get path => _delegate.path;

  @override
  Future<FileStat> stat() async {
    statCalls++;
    if (!_entered.isCompleted) _entered.complete();
    await _gate.future;
    return _staleStat;
  }

  @override
  Future<bool> exists() => _delegate.exists();

  @override
  Future<File> delete({bool recursive = false}) async {
    await _delegate.delete(recursive: recursive);
    return this;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _delegate.open(mode: mode);

  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      _delegate.openRead(start, end);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

class _FileState {
  final files = <_MemoryFile>[];
}

class _MemoryRandomAccessFile implements RandomAccessFile {
  _MemoryRandomAccessFile(this._owner);

  final _MemoryFile _owner;
  bool closed = false;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    _owner.bytesWritten += (end ?? buffer.length) - start;
    return this;
  }

  @override
  Future<RandomAccessFile> flush() async => this;

  @override
  Future<void> close() async {
    closed = true;
    _owner.closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

class _MemoryFile implements File {
  _MemoryFile(this.path, this._state);

  @override
  final String path;
  final _FileState _state;
  bool existsValue = false;
  bool closed = false;
  bool deleted = false;
  int bytesWritten = 0;
  String? publishedPath;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    existsValue = true;
    _state.files.add(this);
    return _MemoryRandomAccessFile(this);
  }

  @override
  Future<bool> exists() async => existsValue;

  @override
  Future<File> rename(String newPath) async {
    publishedPath = newPath;
    existsValue = false;
    return _MemoryFile(newPath, _state);
  }

  @override
  Future<File> delete({bool recursive = false}) async {
    deleted = true;
    existsValue = false;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

class _RenameHookFileOperations implements MirrorArtifactFileOperations {
  _RenameHookFileOperations(this.onRename);

  final void Function() onRename;
  final IoMirrorArtifactFileOperations _delegate =
      const IoMirrorArtifactFileOperations();

  @override
  Future<FileSystemEntityType> type(String path) => _delegate.type(path);

  @override
  Future<MirrorArtifactSink> openPartial(String path) =>
      _delegate.openPartial(path);

  @override
  void rename(String from, String to) {
    _delegate.rename(from, to);
    onRename();
  }

  @override
  Future<void> deleteIfExists(String path) => _delegate.deleteIfExists(path);
}

class _SyntheticCredentialStore implements CredentialStore {
  _SyntheticCredentialStore(this.value);

  String? value;

  @override
  Future<String?> read({required String key}) async => value;

  @override
  Future<void> write({required String key, required String value}) async {
    this.value = value;
  }

  @override
  Future<void> delete({required String key}) async {
    value = null;
  }
}

class _Installer extends ApkInstaller {
  _Installer() : super(platformIsAndroid: true);

  bool allowed = true;
  bool valid = true;
  int permissionRequests = 0;
  int installs = 0;
  final calls = <String>[];
  final permissionRequested = Completer<void>();
  Completer<void>? permissionGate;
  Completer<void>? canInstallGate;
  Completer<void>? canInstallEntered;

  @override
  Future<bool> isValidApk(String path) async {
    calls.add('validate:$path');
    return valid;
  }

  @override
  Future<bool> canInstallPackages() async {
    calls.add('permission');
    final entered = canInstallEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    if (canInstallGate case final gate?) await gate.future;
    return allowed;
  }

  @override
  Future<void> requestInstallPermission() async {
    calls.add('request');
    permissionRequests++;
    if (!permissionRequested.isCompleted) permissionRequested.complete();
    if (permissionGate case final gate?) await gate.future;
  }

  @override
  Future<bool> installApk(String apkPath) async {
    calls.add('install:$apkPath');
    installs++;
    return true;
  }
}

UpdateCheckService _service(
  AndroidUpdater updater,
  MockSettingsService settings,
) => UpdateCheckService(
  settingsService: settings,
  webUIStorage: WebUIStorage(SettingsController(settings)),
  updater: updater,
  platformIsAndroid: true,
  platformIsMacOS: false,
  externallyManaged: false,
);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('android-mirror-update-');
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  group('AndroidUpdater mirror discovery', () {
    test('disabling Android routing makes no mirror request and keeps GitHub behavior', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.host == 'api.github.com') {
          return _textResponse(_githubReleasesJson());
        }
        return _bytesResponse([], status: 404);
      });
      final updater = AndroidUpdater(
        owner: 'decentespresso',
        repo: 'decaid',
        httpClient: client,
        platformIsAndroid: true,
        mirrorResolver: MirrorReleaseResolver(
          client: client,
          disabledPlatforms: {_platform},
        ),
      );
      addTearDown(updater.dispose);

      final update = await updater.checkForUpdate('0.9.4');

      expect(update?.version, '0.9.5');
      expect(
        update?.downloadUrl,
        'https://example.com/decent-android-0.9.5.apk',
      );
      expect(requests.map((request) => request.url), [
        Uri.parse(
          'https://api.github.com/repos/decentespresso/decaid/releases',
        ),
      ]);
    });

    test('default policy resolves stable and beta APK candidates without GitHub calls', () async {
      final stable = _entry(
        channel: 'stable',
        tag: 'v0.9.5',
        bytes: _payloadA,
        body: 'stable notes',
      );
      final beta = _entry(
        channel: 'beta',
        tag: 'v0.9.6-beta.1',
        bytes: _payloadB,
        body: 'beta notes',
      );
      final metadata = _metadata([stable, beta]);
      final stableRequests = <http.BaseRequest>[];
      final stableClient = MockClient.streaming((request, body) async {
        stableRequests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(metadata);
        }
        return _bytesResponse([], status: 404);
      });
      final stableUpdater = _updater(
        stableClient,
        _fixtureResolver(stableClient),
      );
      addTearDown(stableUpdater.dispose);

      final stableUpdate = await stableUpdater.checkForUpdate('0.9.4');

      expect(stableUpdate?.version, '0.9.5');
      expect(stableUpdate?.tagName, 'v0.9.5');
      expect(stableUpdate?.releaseNotes, 'stable notes');
      expect(stableUpdate?.isPrerelease, isFalse);
      expect(stableUpdate?.mirrorDescriptor?.channel, 'stable');
      expect(
        stableUpdate?.mirrorDescriptor?.asset,
        'decaid-android-v0.9.5.apk',
      );
      expect(stableUpdate?.mirrorDescriptor?.sha256, _sha(_payloadA));
      expect(stableRequests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
      ]);

      final betaRequests = <http.BaseRequest>[];
      final betaClient = MockClient.streaming((request, body) async {
        betaRequests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(metadata);
        }
        return _bytesResponse([], status: 404);
      });
      final betaUpdater = _updater(betaClient, _fixtureResolver(betaClient));
      addTearDown(betaUpdater.dispose);

      final betaUpdate = await betaUpdater.checkForUpdate(
        '0.9.5',
        channel: UpdateChannel.beta,
      );

      expect(betaUpdate?.version, '0.9.6-beta.1');
      expect(betaUpdate?.tagName, 'v0.9.6-beta.1');
      expect(betaUpdate?.releaseNotes, 'beta notes');
      expect(betaUpdate?.isPrerelease, isTrue);
      expect(betaUpdate?.mirrorDescriptor?.channel, 'beta');
      expect(betaUpdate?.mirrorDescriptor?.includePrerelease, isTrue);
      expect(betaRequests, isNotEmpty);
      expect(
        betaRequests.every(
          (request) => request.url.path.endsWith('/channels.json'),
        ),
        isTrue,
      );
      expect(
        betaRequests.any((request) => request.url.host == 'api.github.com'),
        isFalse,
      );
    });

    test(
      'beta compares stable and beta and retains a valid alternative',
      () async {
        final cases = <(String, List<Map<String, Object?>>, String)>[
          (
            'stable final outranks beta prerelease',
            [
              _entry(channel: 'stable', tag: 'v0.9.6', bytes: _payloadA),
              _entry(channel: 'beta', tag: 'v0.9.5-beta.3', bytes: _payloadB),
            ],
            '0.9.6',
          ),
          (
            'unavailable stable does not suppress beta',
            [
              _entry(
                channel: 'stable',
                tag: 'v0.9.5',
                bytes: _payloadA,
                status: 'unavailable',
              ),
              _entry(channel: 'beta', tag: 'v0.9.7-beta.1', bytes: _payloadB),
            ],
            '0.9.7-beta.1',
          ),
          (
            'unavailable beta does not suppress stable',
            [
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              _entry(
                channel: 'beta',
                tag: 'v0.9.6-beta.1',
                bytes: _payloadB,
                status: 'unavailable',
              ),
            ],
            '0.9.5',
          ),
        ];

        for (final (reason, entries, expectedVersion) in cases) {
          final client = MockClient.streaming((request, body) async {
            if (request.url.path.endsWith('/channels.json')) {
              return _textResponse(_metadata(entries));
            }
            return _bytesResponse([], status: 404);
          });
          final updater = _updater(client, _fixtureResolver(client));
          addTearDown(updater.dispose);

          final update = await updater.checkForUpdate(
            '0.9.4',
            channel: UpdateChannel.beta,
          );

          expect(update?.version, expectedVersion, reason: reason);
        }
      },
    );

    test('unavailable Beta metadata falls through to bounded GitHub Beta instead of reporting current', () async {
      final requests = <http.BaseRequest>[];
      final metadata = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
        _entry(
          channel: 'beta',
          tag: 'v0.9.6-beta.1',
          bytes: _payloadB,
          status: 'unavailable',
        ),
      ]);
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(metadata);
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse(
            _githubReleasesJson(
              tag: 'v0.9.6-beta.1',
              url: 'https://example.com/decent-android-0.9.6-beta.1.apk',
              prerelease: true,
            ),
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);

      final update = await updater.checkForUpdate(
        '0.9.5',
        channel: UpdateChannel.beta,
      );

      expect(update?.version, '0.9.6-beta.1');
      expect(update?.isPrerelease, isTrue);
      expect(update?.mirrorDescriptor, isNull);
      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse(
          'https://api.github.com/repos/decentespresso/decaid/releases',
        ),
      ]);
    });

    test('valid current Beta metadata avoids GitHub fallback', () async {
      final requests = <http.BaseRequest>[];
      final metadata = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
        _entry(channel: 'beta', tag: 'v0.9.6-beta.1', bytes: _payloadB),
      ]);
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(metadata);
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse(
            _githubReleasesJson(
              tag: 'v0.9.7-beta.1',
              url: 'https://example.com/decent-android-0.9.7-beta.1.apk',
              prerelease: true,
            ),
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);

      final update = await updater.checkForUpdate(
        '0.9.6-beta.1',
        channel: UpdateChannel.beta,
      );

      expect(update, isNull);
      expect(requests, hasLength(2));
      expect(
        requests.every(
          (request) => request.url.path.endsWith('/channels.json'),
        ),
        isTrue,
      );
    });

    test('unavailable Beta with a newer Stable alternative survives GitHub failure', () async {
      final requests = <http.BaseRequest>[];
      final metadata = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
        _entry(
          channel: 'beta',
          tag: 'v0.9.6-beta.1',
          bytes: _payloadB,
          status: 'unavailable',
        ),
      ]);
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(metadata);
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse('unavailable', status: 503);
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);

      final update = await updater.checkForUpdate(
        '0.9.4',
        channel: UpdateChannel.beta,
      );

      expect(update?.version, '0.9.5');
      expect(update?.mirrorDescriptor?.channel, 'stable');
      expect(requests.map((request) => request.url.host), [
        'fast.decentespresso.com',
        'fast.decentespresso.com',
        'api.github.com',
      ]);
    });

    test('already-current mirror release avoids GitHub fallback and artifact transfers', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);

      expect(await updater.checkForUpdate('0.9.5'), isNull);

      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
      ]);
    });

    test('invalid mirror metadata follows bounded GitHub discovery', () async {
      final metadataVariants = <String>[
        _metadata([
          _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
        ], reconciledAt: '2026-12-07T07:59:59Z'),
        '{invalid',
        _metadata([
          _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
        ], syncStatus: 'error'),
        _metadata([
          _entry(
            channel: 'stable',
            tag: 'v0.9.5',
            bytes: _payloadA,
            status: 'unavailable',
          ),
        ]),
      ];

      for (final metadata in metadataVariants) {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(metadata);
          }
          if (request.url.host == 'api.github.com') {
            final padding = ' ' * mirrorMetadataMaxBytes;
            return _textResponse('$padding${_githubReleasesJson()}');
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);

        final update = await updater.checkForUpdate('0.9.4');

        expect(update?.version, '0.9.5');
        expect(
          update?.downloadUrl,
          'https://example.com/decent-android-0.9.5.apk',
        );
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          Uri.parse(
            'https://api.github.com/repos/decentespresso/decaid/releases',
          ),
        ]);
      }
    });

    test('disposing during gated discovery stops later channel and GitHub requests', () async {
      final requests = <http.BaseRequest>[];
      final metadataEntered = Completer<void>();
      final metadataGate = Completer<void>();
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          if (!metadataEntered.isCompleted) metadataEntered.complete();
          await metadataGate.future;
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
            status: 503,
          );
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse(_githubReleasesJson());
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      final pending = updater.checkForUpdate(
        '0.9.4',
        channel: UpdateChannel.beta,
      );
      await metadataEntered.future;
      updater.dispose();
      metadataGate.complete();

      final result = await pending.timeout(const Duration(seconds: 2));

      expect(result, isNull);
      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
      ]);
    });

    test('non-Android platform keeps GitHub discovery', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse(_githubReleasesJson());
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(
        client,
        _fixtureResolver(client),
        platformIsAndroid: false,
      );
      addTearDown(updater.dispose);

      final update = await updater.checkForUpdate('0.9.4');

      expect(update?.version, '0.9.5');
      expect(update?.mirrorDescriptor, isNull);
      expect(requests.map((request) => request.url), [
        Uri.parse(
          'https://api.github.com/repos/decentespresso/decaid/releases',
        ),
      ]);
    });

    test('production Android policy enables streaming APKs', () {
      final policy = mirrorReleasePolicies.singleWhere(
        (policy) => policy.repository == _repo && policy.platform == _platform,
      );
      expect(policy.enabled, isTrue);
      expect(policy.maxArtifactBytes, mirrorApkArtifactMaxBytes);
      expect(policy.streamOnly, isTrue);
    });

    test(
      'GitHub discovery fallback rejects an oversized declared release list',
      () async {
        final requests = <http.BaseRequest>[];
        var canceled = false;
        final body = StreamController<List<int>>();
        body.onCancel = () {
          canceled = true;
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse('unavailable', status: 503);
          }
          if (request.url.host == 'api.github.com') {
            return http.StreamedResponse(
              body.stream,
              200,
              contentLength: githubReleaseDiscoveryLimits.maxBytes + 1,
            );
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);

        final error = await updater
            .checkForUpdate('0.9.4')
            .then<Object?>((_) => null, onError: (Object error) => error)
            .timeout(const Duration(seconds: 2));

        expect(
          error,
          isA<ReleaseResponseBoundsException>().having(
            (error) => error.reason,
            'reason',
            ReleaseResponseBound.bodyTooLarge,
          ),
        );
        expect(canceled, isTrue);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          Uri.parse(
            'https://api.github.com/repos/decentespresso/decaid/releases',
          ),
        ]);
      },
    );

    test(
      'GitHub discovery fallback rejects an oversized streamed release list',
      () async {
        final requests = <http.BaseRequest>[];
        var canceled = false;
        final body = StreamController<List<int>>();
        body.onCancel = () {
          canceled = true;
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final limit = githubReleaseDiscoveryLimits.maxBytes;
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse('unavailable', status: 503);
          }
          if (request.url.host == 'api.github.com') {
            return http.StreamedResponse(body.stream, 200);
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);
        final pending = updater
            .checkForUpdate('0.9.4')
            .then<Object?>((_) => null, onError: (Object error) => error);
        await Future<void>.delayed(Duration.zero);
        body.add(List<int>.filled(limit, 0x20));
        body.add(const [0x20]);

        final error = await pending.timeout(const Duration(seconds: 2));

        expect(
          error,
          isA<ReleaseResponseBoundsException>().having(
            (error) => error.reason,
            'reason',
            ReleaseResponseBound.bodyTooLarge,
          ),
        );
        expect(canceled, isTrue);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          Uri.parse(
            'https://api.github.com/repos/decentespresso/decaid/releases',
          ),
        ]);
      },
    );

    test(
      'GitHub discovery fallback bounds stalled headers without retrying',
      () {
        fakeAsync((time) {
          final requests = <http.BaseRequest>[];
          final apiResponse = Completer<http.StreamedResponse>();
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url.path.endsWith('/channels.json')) {
              return _textResponse('unavailable', status: 503);
            }
            if (request.url.host == 'api.github.com') {
              return apiResponse.future;
            }
            return _bytesResponse([], status: 404);
          });
          final updater = _updater(client, _fixtureResolver(client));
          addTearDown(updater.dispose);
          Object? failure;
          updater
              .checkForUpdate('0.9.4')
              .then<void>((_) {}, onError: (Object error) => failure = error);
          time.flushMicrotasks();
          expect(requests, hasLength(2));
          time.elapse(const Duration(seconds: 14));
          time.flushMicrotasks();
          expect(failure, isNull);
          time.elapse(const Duration(seconds: 1));
          time.flushMicrotasks();

          expect(
            failure,
            isA<ReleaseResponseBoundsException>().having(
              (error) => error.reason,
              'reason',
              ReleaseResponseBound.timedOut,
            ),
          );
          time.elapse(const Duration(minutes: 1));
          time.flushMicrotasks();
          expect(requests, hasLength(2));
        });
      },
    );

    test(
      'GitHub discovery fallback bounds stalled bodies without retrying',
      () {
        fakeAsync((time) {
          final requests = <http.BaseRequest>[];
          var canceled = false;
          final body = StreamController<List<int>>();
          body.onCancel = () {
            canceled = true;
          };
          addTearDown(() {
            if (!body.isClosed) unawaited(body.close());
          });
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url.path.endsWith('/channels.json')) {
              return _textResponse('unavailable', status: 503);
            }
            if (request.url.host == 'api.github.com') {
              return http.StreamedResponse(body.stream, 200);
            }
            return _bytesResponse([], status: 404);
          });
          final updater = _updater(client, _fixtureResolver(client));
          addTearDown(updater.dispose);
          Object? failure;
          updater
              .checkForUpdate('0.9.4')
              .then<void>((_) {}, onError: (Object error) => failure = error);
          time.flushMicrotasks();
          expect(requests, hasLength(2));
          time.elapse(const Duration(seconds: 15));
          time.elapse(const Duration(milliseconds: 200));
          time.flushMicrotasks();

          expect(
            failure,
            isA<ReleaseResponseBoundsException>().having(
              (error) => error.reason,
              'reason',
              ReleaseResponseBound.timedOut,
            ),
          );
          expect(canceled, isTrue);
          time.elapse(const Duration(minutes: 1));
          time.flushMicrotasks();
          expect(requests, hasLength(2));
        });
      },
    );

    test('disabling Android routing keeps the legacy unbounded GitHub discovery path', () async {
      final requests = <http.BaseRequest>[];
      final padding = ' ' * (githubReleaseDiscoveryLimits.maxBytes + 1);
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.host == 'api.github.com') {
          return _textResponse(_githubReleasesJson() + padding);
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(
        client,
        MirrorReleaseResolver(
          client: client,
          now: () => _now,
          disabledPlatforms: {_platform},
        ),
      );
      addTearDown(updater.dispose);

      final update = await updater
          .checkForUpdate('0.9.4')
          .timeout(const Duration(seconds: 2));

      expect(update?.version, '0.9.5');
      expect(requests.map((request) => request.url), [
        Uri.parse(
          'https://api.github.com/repos/decentespresso/decaid/releases',
        ),
      ]);
    });
  });

  group('AndroidUpdater mirror transfer', () {
    test('streams mirror APK with progress and verified bytes', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return http.StreamedResponse(
            Stream.fromIterable([
              _payloadA.sublist(0, 512),
              _payloadA.sublist(512),
            ]),
            200,
            contentLength: _payloadA.length,
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);

      final update = await updater.checkForUpdate('0.9.4');
      final progress = <double>[];
      final path = await updater.downloadUpdate(
        update!,
        cacheDir: root,
        onProgress: progress.add,
      );

      expect(path, _mirrorPathFor(root, _payloadA));
      expect(path, isNot('${root.path}/update_0.9.5.apk'));
      expect(await File(path).readAsBytes(), _payloadA);
      expect(progress, isNotEmpty);
      expect(progress.last, 1.0);
      for (var index = 1; index < progress.length; index++) {
        expect(progress[index], greaterThanOrEqualTo(progress[index - 1]));
      }
      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        _mirrorUrl('v0.9.5'),
      ]);
      expect(root.listSync().map((entity) => entity.uri), [File(path).uri]);
    });

    test(
      'ordinary transport failure falls back only to the exact GitHub artifact',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            throw http.ClientException('mirror unavailable', request.url);
          }
          if (request.url == _githubUrl('v0.9.5')) {
            return _bytesResponse(_payloadA);
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);

        final update = await updater.checkForUpdate('0.9.4');
        final path = await updater.downloadUpdate(update!, cacheDir: root);

        expect(await File(path).readAsBytes(), _payloadA);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          _mirrorUrl('v0.9.5'),
          _githubUrl('v0.9.5'),
        ]);
      },
    );

    test(
      'integrity failure aborts without fallback and removes untrusted data',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            return _bytesResponse(_payloadB);
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);

        final update = await updater.checkForUpdate('0.9.4');

        await expectLater(
          updater.downloadUpdate(update!, cacheDir: root),
          throwsA(isA<MirrorArtifactIntegrityException>()),
        );
        expect(root.listSync(), isEmpty);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          _mirrorUrl('v0.9.5'),
        ]);
      },
    );

    test('mirror download uses a mirror-only cache path and leaves direct GitHub files intact', () async {
      final directPath = '${root.path}/update_0.9.5.apk';
      await File(directPath).writeAsBytes(const [9, 9]);
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return _bytesResponse(_payloadA);
        }
        if (request.url.toString() == 'https://example.com/direct-0.9.5.apk') {
          return _bytesResponse(_payloadB);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);

      final mirrorUpdate = await updater.checkForUpdate('0.9.4');
      final mirrorPath = await updater.downloadUpdate(
        mirrorUpdate!,
        cacheDir: root,
      );

      expect(mirrorPath, _mirrorPathFor(root, _payloadA));
      expect(mirrorPath, isNot(directPath));
      expect(await File(directPath).readAsBytes(), [9, 9]);
      expect(await File(mirrorPath).readAsBytes(), _payloadA);

      final directUpdate = UpdateInfo(
        version: '0.9.5',
        downloadUrl: 'https://example.com/direct-0.9.5.apk',
        releaseNotes: '',
        isPrerelease: false,
        tagName: 'v0.9.5',
      );
      final downloadedDirect = await updater.downloadUpdate(
        directUpdate,
        cacheDir: root,
      );

      expect(downloadedDirect, directPath);
      expect(await File(directPath).readAsBytes(), _payloadB);
      expect(
        await updater.installUpdate(downloadedDirect),
        ApkInstallOutcome.installerLaunched,
      );
      expect(installer.installs, 1);
    });

    test('forged descriptor tag cannot delete an existing destination before resolver validation', () async {
      final directPath = '${root.path}/update_0.9.5.apk';
      await File(directPath).writeAsBytes(const [9, 9]);
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);
      final forged = UpdateInfo(
        version: '0.9.5',
        downloadUrl: _githubUrl('v0.9.5').toString(),
        releaseNotes: '',
        isPrerelease: false,
        tagName: 'v0.9.5',
        mirrorDescriptor: _forgedDescriptor(
          tag: 'v0.9.5',
          bytes: _payloadA,
          mirrorUrl: Uri.parse('https://evil.example:443/update.apk'),
        ),
      );

      await expectLater(
        updater.downloadUpdate(forged, cacheDir: root),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );

      expect(await File(directPath).readAsBytes(), [9, 9]);
      expect(requests, isEmpty);
    });

    test('same-tag digest refresh keeps the old verified artifact identity at its own path', () async {
      var metadata = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
      ]);
      var artifact = _payloadA;
      final client = MockClient.streaming((request, body) async {
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(metadata);
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return _bytesResponse(artifact);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);

      final first = await updater.checkForUpdate('0.9.4');
      final firstPath = await updater.downloadUpdate(first!, cacheDir: root);

      metadata = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadB),
      ]);
      artifact = _payloadB;
      final second = await updater.checkForUpdate('0.9.4');
      final secondPath = await updater.downloadUpdate(second!, cacheDir: root);

      expect(firstPath, _mirrorPathFor(root, _payloadA));
      expect(secondPath, _mirrorPathFor(root, _payloadB));
      expect(secondPath, isNot(firstPath));
      expect(await File(firstPath).readAsBytes(), _payloadA);
      expect(await File(secondPath).readAsBytes(), _payloadB);
      expect(
        await updater.installUpdate(firstPath),
        ApkInstallOutcome.installerLaunched,
      );
      expect(installer.installs, 1);
    });

    test('failed mirror refresh retains the cached identity binding', () async {
      var artifact = _payloadA;
      final client = MockClient.streaming((request, body) async {
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return _bytesResponse(artifact);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);
      final update = await updater.checkForUpdate('0.9.4');
      final path = await updater.downloadUpdate(update!, cacheDir: root);

      artifact = _payloadB;
      await expectLater(
        updater.downloadUpdate(update, cacheDir: root),
        throwsA(isA<MirrorArtifactIntegrityException>()),
      );
      expect(await File(path).readAsBytes(), _payloadA);
      await File(path).writeAsBytes(_payloadB);

      await expectLater(
        updater.installUpdate(path),
        throwsA(isA<MirrorArtifactIntegrityException>()),
      );
      expect(installer.installs, 0);
    });

    test('disposal during a mirror download cancels without partial data or fallback', () async {
      final requests = <http.BaseRequest>[];
      final body = StreamController<List<int>>();
      final listened = Completer<void>();
      body.onListen = () => listened.complete();
      var canceled = false;
      body.onCancel = () {
        canceled = true;
      };
      addTearDown(() => body.close());
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return http.StreamedResponse(
            body.stream,
            200,
            contentLength: _payloadA.length,
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      final update = await updater.checkForUpdate('0.9.4');
      final pending = updater.downloadUpdate(update!, cacheDir: root);
      await listened.future;

      updater.dispose();

      await expectLater(
        pending,
        throwsA(isA<MirrorApkTransferCancelledException>()),
      );
      expect(canceled, isTrue);
      expect(root.listSync(), isEmpty);
      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        _mirrorUrl('v0.9.5'),
      ]);
    });

    test(
      'disposal after publication never deletes the shared verified artifact',
      () async {
        final client = MockClient.streaming((request, _) async {
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            return _bytesResponse(_payloadA);
          }
          return _bytesResponse([], status: 404);
        });
        late AndroidUpdater updater;
        final resolver = MirrorReleaseResolver(
          client: client,
          now: () => _now,
          artifactFileOperations: _RenameHookFileOperations(() {
            updater.dispose();
          }),
        );
        addTearDown(resolver.dispose);
        updater = _updater(client, resolver);
        final update = await updater.checkForUpdate('0.9.4');
        final path = _mirrorPathFor(root, _payloadA);

        await expectLater(
          updater.downloadUpdate(update!, cacheDir: root),
          throwsA(isA<MirrorApkTransferCancelledException>()),
        );

        expect(await File(path).exists(), isTrue);
        expect(await File(path).readAsBytes(), _payloadA);
        expect(root.listSync().map((entity) => entity.uri), [File(path).uri]);
      },
    );

    test(
      'direct APK downloads cancel the response body on a malformed redirect',
      () async {
        final requests = <http.BaseRequest>[];
        var canceled = false;
        final body = StreamController<List<int>>();
        body.onCancel = () {
          canceled = true;
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          return http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': 'https://['},
          );
        });
        final updater = AndroidUpdater(
          owner: 'decentespresso',
          repo: 'decaid',
          httpClient: client,
          platformIsAndroid: true,
          now: () => _now,
        );
        addTearDown(updater.dispose);
        final update = UpdateInfo(
          version: '0.9.5',
          downloadUrl: 'https://example.com/decent-android-0.9.5.apk',
          releaseNotes: '',
          isPrerelease: false,
          tagName: 'v0.9.5',
        );

        final error = await updater
            .downloadUpdate(update, cacheDir: root)
            .then<Object?>((_) => null, onError: (Object error) => error)
            .timeout(const Duration(seconds: 2));

        expect(error, isA<FormatException>());
        expect(error, isNot(isA<http.ClientException>()));
        expect(canceled, isTrue);
        expect(requests.map((request) => request.url), [
          Uri.parse('https://example.com/decent-android-0.9.5.apk'),
        ]);
        expect(root.listSync(), isEmpty);
      },
    );

    test(
      'enabled GitHub discovery fallback rejects a declared oversized APK',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse('unavailable', status: 503);
          }
          if (request.url.host == 'api.github.com') {
            return _textResponse(
              _githubReleasesJson(
                url: 'https://example.com/decent-android-0.9.5.apk',
              ),
            );
          }
          if (request.url.toString() ==
              'https://example.com/decent-android-0.9.5.apk') {
            return http.StreamedResponse(
              Stream.empty(),
              200,
              contentLength: mirrorApkArtifactMaxBytes + 1,
            );
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);
        final update = await updater.checkForUpdate('0.9.4');
        expect(update?.version, '0.9.5');
        expect(update?.mirrorDescriptor, isNull);
        final state = _FileState();

        final error = await IOOverrides.runZoned(
          () => updater
              .downloadUpdate(update!, cacheDir: root)
              .then<Object?>((_) => null, onError: (Object error) => error),
          createFile: (path) => _MemoryFile(path, state),
        ).timeout(const Duration(seconds: 2));

        expect(error, isA<ReleaseResponseSizeException>());
        expect(state.files, isEmpty);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
          Uri.parse(
            'https://api.github.com/repos/decentespresso/decaid/releases',
          ),
          Uri.parse('https://example.com/decent-android-0.9.5.apk'),
        ]);
      },
    );

    test('enabled GitHub discovery fallback rejects an unknown-length oversized APK', () async {
      final chunk = List<int>.filled(1024 * 1024, 0);
      final chunkCount = mirrorApkArtifactMaxBytes ~/ chunk.length + 1;
      final client = MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse('unavailable', status: 503);
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse(
            _githubReleasesJson(
              url: 'https://example.com/decent-android-0.9.5.apk',
            ),
          );
        }
        if (request.url.toString() ==
            'https://example.com/decent-android-0.9.5.apk') {
          return http.StreamedResponse(
            Stream.fromIterable(List.filled(chunkCount, chunk)),
            200,
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);
      final update = await updater.checkForUpdate('0.9.4');
      final state = _FileState();

      final error = await IOOverrides.runZoned(
        () => updater
            .downloadUpdate(update!, cacheDir: root)
            .then<Object?>((_) => null, onError: (Object error) => error),
        createFile: (path) => _MemoryFile(path, state),
      ).timeout(const Duration(seconds: 20));

      expect(error, isA<ReleaseResponseSizeException>());
      expect(state.files, hasLength(1));
      expect(state.files.single.publishedPath, isNull);
      expect(state.files.single.deleted, isTrue);
      expect(
        state.files.single.bytesWritten,
        lessThanOrEqualTo(mirrorApkArtifactMaxBytes),
      );
    });

    test('enabled GitHub discovery fallback bounds stalled APK headers', () {
      fakeAsync((time) {
        final requests = <http.BaseRequest>[];
        final headers = Completer<http.StreamedResponse>();
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse('unavailable', status: 503);
          }
          if (request.url.host == 'api.github.com') {
            return _textResponse(
              _githubReleasesJson(
                url: 'https://example.com/decent-android-0.9.5.apk',
              ),
            );
          }
          if (request.url.host == 'example.com') {
            return headers.future;
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);
        Object? failure;
        updater.checkForUpdate('0.9.4').then((update) {
          updater
              .downloadUpdate(update!, cacheDir: root)
              .then<void>((_) {}, onError: (Object error) => failure = error);
        });
        time.flushMicrotasks();
        expect(requests, hasLength(3));
        time.elapse(const Duration(seconds: 29));
        time.flushMicrotasks();
        expect(failure, isNull);
        time.elapse(const Duration(seconds: 1));
        time.flushMicrotasks();

        expect(failure, isA<TimeoutException>());
        expect(requests, hasLength(3));
        time.elapse(const Duration(minutes: 5));
        time.flushMicrotasks();
        expect(requests, hasLength(3));
      });
    });

    test('enabled GitHub discovery fallback bounds a stalled APK body', () {
      fakeAsync((time) {
        final requests = <http.BaseRequest>[];
        final body = StreamController<List<int>>();
        var canceled = false;
        body.onCancel = () {
          canceled = true;
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse('unavailable', status: 503);
          }
          if (request.url.host == 'api.github.com') {
            return _textResponse(
              _githubReleasesJson(
                url: 'https://example.com/decent-android-0.9.5.apk',
              ),
            );
          }
          if (request.url.host == 'example.com') {
            return http.StreamedResponse(body.stream, 200, contentLength: 4);
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);
        final state = _FileState();
        Object? failure;
        updater.checkForUpdate('0.9.4').then((update) {
          IOOverrides.runZoned(
            () => updater
                .downloadUpdate(update!, cacheDir: root)
                .then<void>((_) {}, onError: (Object error) => failure = error),
            createFile: (path) => _MemoryFile(path, state),
          );
        });
        time.flushMicrotasks();
        expect(requests, hasLength(3));
        expect(state.files, hasLength(1));
        time.elapse(const Duration(seconds: 29));
        time.flushMicrotasks();
        expect(failure, isNull);
        time.elapse(const Duration(seconds: 1));
        time.flushMicrotasks();

        expect(failure, isA<TimeoutException>());
        expect(canceled, isTrue);
        expect(state.files.single.publishedPath, isNull);
        expect(state.files.single.deleted, isTrue);
        expect(requests, hasLength(3));
      });
    });

    test(
      'enabled GitHub discovery fallback bounds a stalled unsupported redirect',
      () {
        fakeAsync((time) {
          final requests = <http.BaseRequest>[];
          final body = StreamController<List<int>>();
          var canceled = false;
          body.onCancel = () {
            canceled = true;
          };
          addTearDown(() {
            if (!body.isClosed) unawaited(body.close());
          });
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url.path.endsWith('/channels.json')) {
              return _textResponse('unavailable', status: 503);
            }
            if (request.url.host == 'api.github.com') {
              return _textResponse(
                _githubReleasesJson(
                  url: 'https://example.com/decent-android-0.9.5.apk',
                ),
              );
            }
            if (request.url.host == 'example.com') {
              return http.StreamedResponse(
                body.stream,
                302,
                headers: {'location': 'ftp://example.com/not-an-apk'},
              );
            }
            return _bytesResponse([], status: 404);
          });
          final updater = _updater(client, _fixtureResolver(client));
          addTearDown(updater.dispose);
          final state = _FileState();
          Object? failure;
          updater.checkForUpdate('0.9.4').then((update) {
            IOOverrides.runZoned(
              () => updater
                  .downloadUpdate(update!, cacheDir: root)
                  .then<void>(
                    (_) {},
                    onError: (Object error) => failure = error,
                  ),
              createFile: (path) => _MemoryFile(path, state),
            );
          });
          time.flushMicrotasks();
          expect(requests, hasLength(3));
          expect(state.files, isEmpty);
          time.elapse(const Duration(minutes: 21));
          time.flushMicrotasks();

          expect(
            failure,
            isNotNull,
            reason: 'Rejected redirect still draining',
          );
          expect(canceled, isTrue);
          expect(state.files, isEmpty);
          expect(root.listSync(), isEmpty);
          expect(requests.map((request) => request.url), [
            Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
            Uri.parse(
              'https://api.github.com/repos/decentespresso/decaid/releases',
            ),
            Uri.parse('https://example.com/decent-android-0.9.5.apk'),
          ]);
        });
      },
    );

    test('enabled GitHub discovery fallback follows an ordinary HTTPS APK redirect', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse('unavailable', status: 503);
        }
        if (request.url.host == 'api.github.com') {
          return _textResponse(
            _githubReleasesJson(
              url: 'https://example.com/decent-android-0.9.5.apk',
            ),
          );
        }
        if (request.url.host == 'example.com') {
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            302,
            headers: {
              'location': 'https://cdn.example.com/decent-android-0.9.5.apk',
            },
          );
        }
        if (request.url.host == 'cdn.example.com') {
          return _bytesResponse(_payloadA);
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);
      final update = await updater.checkForUpdate('0.9.4');

      final path = await updater
          .downloadUpdate(update!, cacheDir: root)
          .timeout(const Duration(seconds: 5));

      expect(await File(path).readAsBytes(), _payloadA);
      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        Uri.parse(
          'https://api.github.com/repos/decentespresso/decaid/releases',
        ),
        Uri.parse('https://example.com/decent-android-0.9.5.apk'),
        Uri.parse('https://cdn.example.com/decent-android-0.9.5.apk'),
      ]);
    });

    test('enabled GitHub discovery fallback bounds the overall APK transfer deadline', () {
      fakeAsync((time) {
        final requests = <http.BaseRequest>[];
        final body = StreamController<List<int>>();
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse('unavailable', status: 503);
          }
          if (request.url.host == 'api.github.com') {
            return _textResponse(
              _githubReleasesJson(
                url: 'https://example.com/decent-android-0.9.5.apk',
              ),
            );
          }
          if (request.url.host == 'example.com') {
            return http.StreamedResponse(body.stream, 200);
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);
        final state = _FileState();
        Object? failure;
        updater.checkForUpdate('0.9.4').then((update) {
          IOOverrides.runZoned(
            () => updater
                .downloadUpdate(update!, cacheDir: root)
                .then<void>((_) {}, onError: (Object error) => failure = error),
            createFile: (path) => _MemoryFile(path, state),
          );
        });
        time.flushMicrotasks();
        expect(requests, hasLength(3));
        expect(state.files, hasLength(1));
        var chunks = 0;
        for (var index = 0; index < 70 && failure == null; index++) {
          time.elapse(const Duration(seconds: 20));
          time.flushMicrotasks();
          if (failure != null) break;
          body.add([1]);
          time.flushMicrotasks();
          chunks++;
        }

        expect(failure, isA<TimeoutException>());
        expect(chunks, greaterThan(0));
        expect(state.files.single.publishedPath, isNull);
        expect(state.files.single.deleted, isTrue);
        expect(requests, hasLength(3));
      });
    });

    test(
      'disabled Android routing keeps the legacy unbounded APK transfer',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.host == 'api.github.com') {
            return _textResponse(
              _githubReleasesJson(
                url: 'https://example.com/decent-android-0.9.5.apk',
              ),
            );
          }
          if (request.url.toString() ==
              'https://example.com/decent-android-0.9.5.apk') {
            return http.StreamedResponse(
              Stream.empty(),
              200,
              contentLength: mirrorApkArtifactMaxBytes + 1,
            );
          }
          return _bytesResponse([], status: 404);
        });
        final updater = _updater(
          client,
          MirrorReleaseResolver(
            client: client,
            now: () => _now,
            disabledPlatforms: {_platform},
          ),
        );
        addTearDown(updater.dispose);
        final update = await updater.checkForUpdate('0.9.4');
        expect(update?.version, '0.9.5');
        expect(update?.mirrorDescriptor, isNull);
        final state = _FileState();

        final error = await IOOverrides.runZoned(
          () => updater
              .downloadUpdate(update!, cacheDir: root)
              .then<Object?>((_) => null, onError: (Object error) => error),
          createFile: (path) => _MemoryFile(path, state),
        ).timeout(const Duration(seconds: 2));

        expect(error, isA<HttpException>());
        expect(error, isNot(isA<ReleaseResponseSizeException>()));
        expect(requests.map((request) => request.url), [
          Uri.parse(
            'https://api.github.com/repos/decentespresso/decaid/releases',
          ),
          Uri.parse('https://example.com/decent-android-0.9.5.apk'),
        ]);
      },
    );
  });

  group('UpdateCheckService mirror cache and ownership', () {
    late PathProviderPlatform previousPathProvider;

    setUp(() {
      previousPathProvider = PathProviderPlatform.instance;
      final cache = Directory('${root.path}/cache')..createSync();
      PathProviderPlatform.instance = _FakePathProvider(cache.path);
    });

    tearDown(() {
      PathProviderPlatform.instance = previousPathProvider;
    });

    test(
      'skipped mirror release does not download artifacts or call GitHub',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          return _bytesResponse([], status: 404);
        });
        final installer = _Installer();
        final updater = _updater(
          client,
          _fixtureResolver(client),
          apkInstaller: installer,
        );
        addTearDown(updater.dispose);
        final settings = MockSettingsService();
        await settings.setSkippedVersion('0.9.5');
        final service = _service(updater, settings);
        addTearDown(service.dispose);

        final result = await service.checkForUpdate();

        expect(result?.version, '0.9.5');
        expect(service.availableUpdate, isNull);
        expect(service.currentState.phase, AppUpdatePhase.idle);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        ]);
        requests.clear();
        await service.downloadAndInstall();
        expect(service.availableUpdate, isNull);
        expect(installer.calls, isEmpty);
        expect(requests.map((request) => request.url), [
          Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        ]);
      },
    );

    test(
      'same-size modified cached mirror APK is rejected on direct reuse',
      () async {
        var artifactRequests = 0;
        final client = MockClient.streaming((request, body) async {
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            artifactRequests++;
            return _bytesResponse(_payloadA);
          }
          return _bytesResponse([], status: 404);
        });
        final installer = _Installer();
        final updater = _updater(
          client,
          _fixtureResolver(client),
          apkInstaller: installer,
        );
        addTearDown(updater.dispose);
        final service = _service(updater, MockSettingsService());
        addTearDown(service.dispose);
        await service.checkForUpdate();
        final update = service.availableUpdate!;
        final path = await service.downloadUpdate(update, (_) {});
        await File(path).writeAsBytes(_payloadB);
        expect(_payloadB.length, _payloadA.length);

        final fresh = await service.downloadUpdate(update, (_) {});

        expect(fresh, path);
        expect(await File(fresh).readAsBytes(), _payloadA);
        expect(artifactRequests, 2);
        expect(service.downloadedPath, fresh);
        expect(installer.calls, isEmpty);
      },
    );

    test(
      'modified cached mirror APK is rejected before reuse and install',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            return _bytesResponse(_payloadA);
          }
          return _bytesResponse([], status: 404);
        });
        final installer = _Installer();
        final updater = _updater(
          client,
          _fixtureResolver(client),
          apkInstaller: installer,
        );
        addTearDown(updater.dispose);
        final service = _service(updater, MockSettingsService());
        addTearDown(service.dispose);
        await service.checkForUpdate();
        final update = service.availableUpdate!;
        final path = await service.downloadUpdate(update, (_) {});
        await File(path).writeAsBytes(_payloadB);
        final requestsBefore = requests.length;

        await expectLater(
          service.installUpdate(path),
          throwsA(isA<MirrorArtifactIntegrityException>()),
        );

        expect(installer.calls, isEmpty);
        expect(service.downloadedPath, isNull);
        expect(service.currentState.phase, AppUpdatePhase.error);
        expect(File(path).existsSync(), isFalse);
        expect(requests, hasLength(requestsBefore));

        final fresh = await service.downloadUpdate(update, (_) {});
        expect(fresh, path);
        expect(await File(fresh).readAsBytes(), _payloadA);
        expect(service.downloadedPath, fresh);
        expect(
          requests.where((request) => request.url == _mirrorUrl('v0.9.5')),
          hasLength(2),
        );
      },
    );

    test('truncated cached mirror APK cannot be reused', () async {
      var artifactRequests = 0;
      final client = MockClient.streaming((request, body) async {
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          artifactRequests++;
          return _bytesResponse(_payloadA);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);
      final service = _service(updater, MockSettingsService());
      addTearDown(service.dispose);
      await service.checkForUpdate();
      final update = service.availableUpdate!;
      final path = await service.downloadUpdate(update, (_) {});
      await File(path).writeAsBytes(_payloadA.sublist(0, 100));

      final fresh = await service.downloadUpdate(update, (_) {});

      expect(fresh, path);
      expect(await File(fresh).readAsBytes(), _payloadA);
      expect(artifactRequests, 2);
    });

    test('direct install of a truncated cached mirror APK deletes the file when still owned', () async {
      var artifactRequests = 0;
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          artifactRequests++;
          return _bytesResponse(_payloadA);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);
      final service = _service(updater, MockSettingsService());
      addTearDown(service.dispose);
      await service.checkForUpdate();
      final update = service.availableUpdate!;
      final path = await service.downloadUpdate(update, (_) {});
      await File(path).writeAsBytes(_payloadA.sublist(0, 100));
      final requestsBefore = requests.length;

      await expectLater(service.installUpdate(path), throwsStateError);

      expect(File(path).existsSync(), isFalse);
      expect(service.downloadedPath, isNull);
      expect(service.currentState.phase, AppUpdatePhase.error);
      expect(installer.calls, isEmpty);
      expect(artifactRequests, 1);
      expect(requests, hasLength(requestsBefore));
    });

    test(
      'cancelled stale install preflight leaves a verified replacement intact',
      () async {
        final client = MockClient.streaming((request, body) async {
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(
              _metadata([
                _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
              ]),
            );
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            return _bytesResponse(_payloadA);
          }
          return _bytesResponse([], status: 404);
        });
        final resolver = _fixtureResolver(client);
        final installer = _Installer();
        final updater = _updater(client, resolver, apkInstaller: installer);
        addTearDown(updater.dispose);
        final service = _service(updater, MockSettingsService());
        addTearDown(service.dispose);
        await service.checkForUpdate();
        final update = service.availableUpdate!;
        final path = await service.downloadUpdate(update, (_) {});
        await File(path).writeAsBytes(_payloadA.sublist(0, 100));
        final staleStat = await File(path).stat();
        final statEntered = Completer<void>();
        final statGate = Completer<void>();
        addTearDown(() {
          if (!statGate.isCompleted) statGate.complete();
        });
        final gated = _GatedStatFile(
          File(path),
          staleStat,
          statEntered,
          statGate,
        );
        final pending = IOOverrides.runZoned(
          () => service.installUpdate(path),
          createFile: (candidate) {
            expect(candidate, path);
            return gated;
          },
        );
        final outcomeFuture = pending.then<Object?>(
          (value) => value,
          onError: (Object error) => error,
        );
        await statEntered.future.timeout(const Duration(milliseconds: 500));
        expect(gated.statCalls, 1);
        service.cancelInstallAttempt();
        final replacement = await resolver.downloadApkToFile(
          update.mirrorDescriptor!,
          destinationPath: path,
        );
        expect(replacement.sha256, update.mirrorDescriptor!.sha256);
        expect(await File(path).readAsBytes(), _payloadA);
        statGate.complete();
        final outcome = await outcomeFuture.timeout(const Duration(seconds: 2));
        expect(outcome, ApkInstallOutcome.cancelled);
        expect(installer.calls, isEmpty);
        expect(await File(path).exists(), isTrue);
        expect(await File(path).readAsBytes(), _payloadA);
      },
    );

    test('service mirror installation avoids duplicate cache digest reads before updater verification', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return _bytesResponse(_payloadA);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer()
        ..allowed = false
        ..permissionGate = Completer<void>();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);
      final service = _service(updater, MockSettingsService());
      addTearDown(service.dispose);
      await service.checkForUpdate();
      final update = service.availableUpdate!;
      final path = await service.downloadUpdate(update, (_) {});
      final gated = _GatedReadFile(
        File(path),
        (delegate) => delegate.openRead(),
      );

      final installing = IOOverrides.runZoned(
        () => service.installUpdate(path),
        createFile: (candidate) {
          expect(candidate, path);
          return gated;
        },
      );
      await installer.permissionRequested.future;
      installer.allowed = true;
      installer.permissionGate!.complete();

      expect(await installing, ApkInstallOutcome.installerLaunched);
      expect(installer.installs, 1);
      expect(gated.reads, 2);
    });

    test(
      'same-tag digest change rejects the stale candidate and cached identity',
      () async {
        final metadataA = _metadata([
          _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
        ]);
        final metadataB = _metadata([
          _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadB),
        ]);
        var metadata = metadataA;
        var artifact = _payloadA;
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return _textResponse(metadata);
          }
          if (request.url == _mirrorUrl('v0.9.5')) {
            return _bytesResponse(artifact);
          }
          return _bytesResponse([], status: 404);
        });
        final installer = _Installer();
        final updater = _updater(
          client,
          _fixtureResolver(client),
          apkInstaller: installer,
        );
        addTearDown(updater.dispose);
        final service = _service(updater, MockSettingsService());
        addTearDown(service.dispose);
        await service.checkForUpdate();
        final first = service.availableUpdate!;
        final path = await service.downloadUpdate(first, (_) {});
        expect(await File(path).readAsBytes(), _payloadA);
        final artifactCountAfterFirst = requests
            .where((request) => request.url == _mirrorUrl('v0.9.5'))
            .length;

        metadata = metadataB;
        artifact = _payloadB;
        await service.checkForUpdate();
        final second = service.availableUpdate!;

        expect(second.version, first.version);
        expect(
          second.mirrorDescriptor?.sha256,
          isNot(first.mirrorDescriptor?.sha256),
        );
        expect(service.downloadedPath, isNull);
        await expectLater(
          service.downloadUpdate(first, (_) {}),
          throwsStateError,
        );
        await expectLater(service.installUpdate(path), throwsStateError);
        expect(
          requests.where((request) => request.url == _mirrorUrl('v0.9.5')),
          hasLength(artifactCountAfterFirst),
        );
        expect(installer.installs, 0);

        final fresh = await service.downloadUpdate(second, (_) {});

        expect(fresh, isNot(path));
        expect(
          fresh,
          _mirrorPathFor(Directory('${root.path}/cache'), _payloadB),
        );
        expect(await File(fresh).readAsBytes(), _payloadB);
        expect(await File(path).readAsBytes(), _payloadA);
        expect(service.downloadedPath, fresh);
        expect(
          requests.where((request) => request.url == _mirrorUrl('v0.9.5')),
          hasLength(artifactCountAfterFirst + 1),
        );
      },
    );

    test('an older overlapping discovery cannot restore an obsolete same-tag cache entry', () async {
      final metadataA = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
      ]);
      final metadataB = _metadata([
        _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadB),
      ]);
      var channelsRequests = 0;
      var artifact = _payloadA;
      final earlyEntered = Completer<void>();
      final earlyGate = Completer<void>();
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          channelsRequests++;
          if (channelsRequests == 1) return _textResponse(metadataA);
          if (channelsRequests == 2) {
            if (!earlyEntered.isCompleted) earlyEntered.complete();
            await earlyGate.future;
            return _textResponse(metadataA);
          }
          return _textResponse(metadataB);
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return _bytesResponse(artifact);
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      addTearDown(updater.dispose);
      final service = _service(updater, MockSettingsService());
      addTearDown(service.dispose);
      await service.checkForUpdate();
      final first = service.availableUpdate!;
      final pathA = await service.downloadUpdate(first, (_) {});
      expect(await File(pathA).readAsBytes(), _payloadA);
      expect(service.downloadedPath, pathA);
      artifact = _payloadB;

      final early = service.checkForUpdate();
      await earlyEntered.future;
      final later = await service.checkForUpdate();
      expect(later?.mirrorDescriptor?.sha256, _sha(_payloadB));
      expect(
        service.availableUpdate?.mirrorDescriptor?.sha256,
        _sha(_payloadB),
      );
      expect(service.downloadedPath, isNull);

      earlyGate.complete();
      final earlyResult = await early;

      expect(
        earlyResult?.mirrorDescriptor?.sha256,
        _sha(_payloadB),
        reason: 'superseded discovery must not restore the older descriptor',
      );
      expect(
        service.availableUpdate?.mirrorDescriptor?.sha256,
        _sha(_payloadB),
      );
      expect(service.downloadedPath, isNull);
      await expectLater(
        service.downloadUpdate(first, (_) {}),
        throwsStateError,
      );
      await expectLater(service.installUpdate(pathA), throwsStateError);
      expect(installer.installs, 0);

      final fresh = await service.downloadUpdate(
        service.availableUpdate!,
        (_) {},
      );
      expect(fresh, _mirrorPathFor(Directory('${root.path}/cache'), _payloadB));
      expect(await File(fresh).readAsBytes(), _payloadB);
      expect(service.downloadedPath, fresh);
    });

    test('fallback progress resets throttle and emits state after a 100 percent mirror attempt', () async {
      final fallbackBody = StreamController<List<int>>();
      final fallbackListened = Completer<void>();
      fallbackBody.onListen = () => fallbackListened.complete();
      addTearDown(() {
        if (!fallbackBody.isClosed) unawaited(fallbackBody.close());
      });
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return http.StreamedResponse(
            Stream<List<int>>.multi((controller) {
              controller.add(_payloadA);
              controller.addError(http.ClientException('connection reset'));
              controller.close();
            }),
            200,
            contentLength: _payloadA.length,
          );
        }
        if (request.url == _githubUrl('v0.9.5')) {
          return http.StreamedResponse(
            fallbackBody.stream,
            200,
            contentLength: _payloadA.length,
          );
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(client, _fixtureResolver(client));
      addTearDown(updater.dispose);
      final service = _service(updater, MockSettingsService());
      addTearDown(service.dispose);
      await service.checkForUpdate();
      final update = service.availableUpdate!;
      final states = <AppUpdateState>[];
      final subscription = service.updateState.listen(states.add);
      addTearDown(subscription.cancel);
      final callback = <double>[];
      final progressSignals = <Completer<void>>[];
      void onProgress(double progress) {
        callback.add(progress);
        for (final signal in progressSignals) {
          if (!signal.isCompleted) signal.complete();
        }
        progressSignals.clear();
      }

      final pending = service.downloadUpdate(update, onProgress);
      await fallbackListened.future;
      expect(callback, [1.0]);

      final quarter = _payloadA.length ~/ 4;
      const expected = <double>[0.25, 0.5, 0.75];
      for (var index = 0; index < expected.length; index++) {
        final signal = Completer<void>();
        progressSignals.add(signal);
        fallbackBody.add(
          _payloadA.sublist(index * quarter, (index + 1) * quarter),
        );
        await signal.future.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(Duration.zero);
        expect(
          callback.last,
          closeTo(expected[index], 0.0001),
          reason: 'callback progress after chunk ${index + 1}',
        );
        expect(
          service.currentState.progress,
          closeTo(expected[index], 0.0001),
          reason: 'state progress after chunk ${index + 1}',
        );
        expect(service.currentState.phase, AppUpdatePhase.downloading);
      }
      final signal = Completer<void>();
      progressSignals.add(signal);
      fallbackBody.add(_payloadA.sublist(3 * quarter));
      await fallbackBody.close();
      await signal.future.timeout(const Duration(seconds: 2));
      final path = await pending;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(path, _mirrorPathFor(Directory('${root.path}/cache'), _payloadA));
      expect(callback.last, 1.0);
      expect(
        states
            .where((state) => state.phase == AppUpdatePhase.downloading)
            .map((state) => state.progress),
        containsAllInOrder([0.25, 0.5, 0.75, 1.0]),
      );
    });

    test('disposing the service cancels an active mirror download without partial data or launch', () async {
      final requests = <http.BaseRequest>[];
      final body = StreamController<List<int>>();
      final listened = Completer<void>();
      body.onListen = () => listened.complete();
      var canceled = false;
      body.onCancel = () {
        canceled = true;
      };
      addTearDown(() => body.close());
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return http.StreamedResponse(
            body.stream,
            200,
            contentLength: _payloadA.length,
          );
        }
        return _bytesResponse([], status: 404);
      });
      final installer = _Installer();
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      final service = _service(updater, MockSettingsService());
      await service.checkForUpdate();
      final installing = service.downloadAndInstall();
      await listened.future;

      service.dispose();

      await installing;
      expect(canceled, isTrue);
      expect(installer.installs, 0);
      expect(installer.calls, isEmpty);
      expect(requests.map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        _mirrorUrl('v0.9.5'),
      ]);
      expect(Directory('${root.path}/cache').listSync(), isEmpty);
    });

    test(
      'externally managed and macOS services keep their existing ownership',
      () async {
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, body) async {
          requests.add(request);
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        });
        final updater = _updater(client, _fixtureResolver(client));
        addTearDown(updater.dispose);
        final managed = UpdateCheckService(
          settingsService: MockSettingsService(),
          webUIStorage: WebUIStorage(SettingsController(MockSettingsService())),
          updater: updater,
          platformIsAndroid: true,
          platformIsMacOS: false,
          externallyManaged: true,
        );
        addTearDown(managed.dispose);
        expect(await managed.checkForUpdate(), isNull);
        final macos = UpdateCheckService(
          settingsService: MockSettingsService(),
          webUIStorage: WebUIStorage(SettingsController(MockSettingsService())),
          updater: updater,
          platformIsAndroid: false,
          platformIsMacOS: true,
          externallyManaged: false,
        );
        addTearDown(macos.dispose);
        expect(await macos.checkForUpdate(), isNull);
        expect(requests, isEmpty);
      },
    );
  });

  group('mirror installer validation and ownership', () {
    Future<(AndroidUpdater, UpdateInfo, String, _Installer)> prepared({
      required _Installer installer,
    }) async {
      final client = MockClient.streaming((request, body) async {
        if (request.url.path.endsWith('/channels.json')) {
          return _textResponse(
            _metadata([
              _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
            ]),
          );
        }
        if (request.url == _mirrorUrl('v0.9.5')) {
          return _bytesResponse(_payloadA);
        }
        return _bytesResponse([], status: 404);
      });
      final updater = _updater(
        client,
        _fixtureResolver(client),
        apkInstaller: installer,
      );
      final update = await updater.checkForUpdate('0.9.4');
      final path = await updater.downloadUpdate(update!, cacheDir: root);
      return (updater, update, path, installer);
    }

    test(
      'valid mirror APK keeps native validation before permission and install',
      () async {
        final installer = _Installer()..valid = false;
        final (updater, _, path, _) = await prepared(installer: installer);
        addTearDown(updater.dispose);

        await expectLater(
          updater.installUpdate(path),
          throwsA(isA<InvalidApkException>()),
        );

        expect(installer.calls, ['validate:$path']);
        expect(installer.installs, 0);
      },
    );

    test(
      'modified mirror APK is rejected before native validation or install',
      () async {
        final installer = _Installer();
        final (updater, _, path, _) = await prepared(installer: installer);
        addTearDown(updater.dispose);
        await File(path).writeAsBytes(_payloadB);

        await expectLater(
          updater.installUpdate(path),
          throwsA(isA<MirrorArtifactIntegrityException>()),
        );

        expect(installer.calls, isEmpty);
        expect(installer.installs, 0);
      },
    );

    test('modification while canInstallPackages is pending is rejected before launch', () async {
      final installer = _Installer()
        ..allowed = true
        ..canInstallGate = Completer<void>()
        ..canInstallEntered = Completer<void>();
      final (updater, _, path, _) = await prepared(installer: installer);
      addTearDown(updater.dispose);
      final pending = updater.installUpdate(path);
      await installer.canInstallEntered!.future;
      await File(path).writeAsBytes(_payloadB);
      installer.canInstallGate!.complete();

      await expectLater(
        pending,
        throwsA(isA<MirrorArtifactIntegrityException>()),
      );

      expect(installer.installs, 0);
      expect(installer.calls, ['validate:$path', 'permission']);
      expect(File(path).existsSync(), isFalse);
    });

    test('cancelling during cache rehash fences the operation before any native validation', () async {
      final installer = _Installer();
      final (updater, _, path, _) = await prepared(installer: installer);
      addTearDown(updater.dispose);
      final body = StreamController<List<int>>();
      final opened = Completer<void>();
      body.onListen = () {
        if (!opened.isCompleted) opened.complete();
      };
      addTearDown(() {
        if (!body.isClosed) unawaited(body.close());
      });
      final gated = _GatedReadFile(File(path), (_) => body.stream);
      final pending = IOOverrides.runZoned(
        () => updater.installUpdate(path),
        createFile: (candidate) {
          expect(candidate, path);
          return gated;
        },
      );
      final result = pending.then<Object?>(
        (value) => value,
        onError: (Object error) => error,
      );
      await opened.future.timeout(const Duration(milliseconds: 500));
      updater.cancelInstall();

      final outcome = await result.timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => 'pending',
      );
      expect(outcome, ApkInstallOutcome.cancelled);
      expect(installer.calls, isEmpty);
      expect(File(path).existsSync(), isTrue);
      await body.close();
    });

    test(
      'cancelling during final verification fences a late installer launch',
      () async {
        final installer = _Installer()..allowed = true;
        final (updater, _, path, _) = await prepared(installer: installer);
        addTearDown(updater.dispose);
        final body = StreamController<List<int>>();
        final opened = Completer<void>();
        body.onListen = () {
          if (!opened.isCompleted) opened.complete();
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        var openCount = 0;
        final gated = _GatedReadFile(File(path), (delegate) {
          openCount++;
          if (openCount == 2) return body.stream;
          return delegate.openRead();
        });
        final pending = IOOverrides.runZoned(
          () => updater.installUpdate(path),
          createFile: (candidate) {
            expect(candidate, path);
            return gated;
          },
        );
        final result = pending.then<Object?>(
          (value) => value,
          onError: (Object error) => error,
        );
        await opened.future.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {},
        );
        expect(opened.isCompleted, isTrue);
        updater.cancelInstall();

        final outcome = await result.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => 'pending',
        );
        expect(outcome, ApkInstallOutcome.cancelled);
        expect(installer.installs, 0);
        expect(installer.calls, ['validate:$path', 'permission']);
        await body.close();
      },
    );

    test('mirror installation verifies once before native validation and once before launch', () async {
      final installer = _Installer()..allowed = true;
      final (updater, _, path, _) = await prepared(installer: installer);
      addTearDown(updater.dispose);
      final gated = _GatedReadFile(
        File(path),
        (delegate) => delegate.openRead(),
      );

      final outcome = await IOOverrides.runZoned(
        () => updater.installUpdate(path),
        createFile: (candidate) {
          expect(candidate, path);
          return gated;
        },
      );

      expect(outcome, ApkInstallOutcome.installerLaunched);
      expect(installer.installs, 1);
      expect(gated.reads, 2);
    });

    test(
      'hash is rechecked after permission before launching the installer',
      () async {
        final installer = _Installer()
          ..allowed = false
          ..permissionGate = Completer<void>();
        final (updater, _, path, _) = await prepared(installer: installer);
        addTearDown(updater.dispose);
        final pending = updater.installUpdate(path);
        await installer.permissionRequested.future;
        await File(path).writeAsBytes(_payloadB);
        installer.allowed = true;
        installer.permissionGate!.complete();

        await expectLater(
          pending,
          throwsA(isA<MirrorArtifactIntegrityException>()),
        );

        expect(installer.installs, 0);
        expect(installer.calls, [
          'validate:$path',
          'permission',
          'request',
          'permission',
          'validate:$path',
        ]);
        expect(File(path).existsSync(), isFalse);
      },
    );

    test(
      'cancelling a mirror permission attempt prevents a late launch',
      () async {
        final installer = _Installer()
          ..allowed = false
          ..permissionGate = Completer<void>();
        final (updater, _, path, _) = await prepared(installer: installer);
        addTearDown(updater.dispose);
        final pending = updater.installUpdate(path);
        await installer.permissionRequested.future;

        updater.cancelInstall();
        installer.allowed = true;
        installer.permissionGate!.complete();

        expect(await pending, ApkInstallOutcome.cancelled);
        expect(installer.installs, 0);
      },
    );

    test(
      'valid mirror APK installs once through the permission flow',
      () async {
        final installer = _Installer()
          ..allowed = false
          ..permissionGate = Completer<void>();
        final (updater, _, path, _) = await prepared(installer: installer);
        addTearDown(updater.dispose);
        final pending = updater.installUpdate(path);
        await installer.permissionRequested.future;
        installer.allowed = true;
        installer.permissionGate!.complete();

        expect(await pending, ApkInstallOutcome.installerLaunched);
        expect(installer.installs, 1);
        expect(installer.calls, [
          'validate:$path',
          'permission',
          'request',
          'permission',
          'validate:$path',
          'install:$path',
        ]);
      },
    );
  });

  test('synthetic GitHub credentials authenticate control and never reach mirror or artifact requests', () async {
    const token = 'ghp-synthetic-android-mirror';
    final requests = <http.BaseRequest>[];
    var metadataUnavailable = true;
    var metadata = _metadata([
      _entry(channel: 'stable', tag: 'v0.9.5', bytes: _payloadA),
    ]);
    final client = MockClient.streaming((request, body) async {
      requests.add(request);
      if (request.url.path.endsWith('/channels.json')) {
        if (metadataUnavailable) {
          return _textResponse('unavailable', status: 503);
        }
        return _textResponse(metadata);
      }
      if (request.url.host == 'api.github.com') {
        return _textResponse(_githubReleasesJson());
      }
      if (request.url == _mirrorUrl('v0.9.5')) {
        return _bytesResponse(
          [],
          status: 302,
          headers: {'location': _githubUrl('v0.9.5').toString()},
        );
      }
      if (request.url == _githubUrl('v0.9.5')) {
        return _bytesResponse(
          [],
          status: 302,
          headers: {'location': _cdn.toString()},
        );
      }
      if (request.url == _cdn) {
        return _bytesResponse(_payloadA);
      }
      return _bytesResponse([], status: 404);
    });
    final store = _SyntheticCredentialStore(token);
    final credentials = GithubCredentialProvider(store: store);
    await credentials.load();
    final updater = AndroidUpdater(
      owner: 'decentespresso',
      repo: 'decaid',
      httpClient: client,
      platformIsAndroid: true,
      mirrorResolver: _fixtureResolver(client),
      credentials: credentials,
      now: () => _now,
    );
    addTearDown(updater.dispose);

    await updater.checkForUpdate('0.9.4');

    expect(requests, hasLength(2));
    expect(requests.first.url.path, endsWith('/channels.json'));
    expect(requests.first.headers['authorization'], isNull);
    expect(requests.first.headers['cookie'], isNull);
    expect(requests.first.headers['proxy-authorization'], isNull);
    expect(requests.first.headers['user-agent'], 'Decaid/${BuildInfo.version}');
    expect(requests.first.url.toString(), isNot(contains(token)));
    for (final value in requests.first.headers.values) {
      expect(value, isNot(contains(token)));
    }
    expect(requests.last.url.host, 'api.github.com');
    expect(requests.last.headers['authorization'], 'Bearer $token');

    requests.clear();
    metadataUnavailable = false;
    final update = await updater.checkForUpdate('0.9.4');
    expect(update?.mirrorDescriptor, isNotNull);
    await updater.downloadUpdate(update!, cacheDir: root);

    expect(requests.map((request) => request.url), [
      Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
      _mirrorUrl('v0.9.5'),
      _githubUrl('v0.9.5'),
      _cdn,
    ]);
    for (final request in requests) {
      expect(request.headers['authorization'], isNull);
      expect(request.headers['cookie'], isNull);
      expect(request.headers['proxy-authorization'], isNull);
      expect(request.headers['user-agent'], 'Decaid/${BuildInfo.version}');
      expect(request.url.toString(), isNot(contains(token)));
      for (final value in request.headers.values) {
        expect(value, isNot(contains(token)));
      }
    }
  });
}
