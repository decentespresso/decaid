import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:reaprime/src/util/remote_error.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/mirror_release_resolver.dart';

final _now = DateTime.parse('2026-12-07T10:00:00Z');
const _repo = 'decentespresso/streamline-js';
const _asset = 'streamline.js-v0.2.38.zip';
const _tag = 'v0.2.38';
final _bytes = <int>[1, 2, 3, 4];
final _sha = sha256.convert(_bytes).toString();

Map<String, dynamic> _entry({
  String platform = '',
  String channel = 'stable',
  String status = 'ok',
  String tag = _tag,
  String asset = _asset,
  String? pointer,
  String? url,
  String? sha256,
  int size = 4,
  String publishedAt = '2026-12-07T09:05:27Z',
  bool prerelease = false,
  String body = 'notes',
}) => {
  'platform': platform,
  'channel': channel,
  'pointer':
      pointer ??
      'https://fast.decentespresso.com:443/$_repo/${platform.isEmpty ? '' : '$platform/'}$channel',
  'status': status,
  'tag': tag,
  'asset': asset,
  'url':
      url ??
      'https://fast.decentespresso.com:443/$_repo/releases/download/$tag/$asset',
  'sha256': sha256 ?? _sha,
  'size': size,
  'published_at': publishedAt,
  'prerelease': prerelease,
  'body': body,
};

String _metadata({
  dynamic syncStatus = 'ok',
  dynamic reconciledAt = '2026-12-07T09:05:34Z',
  List<Map<String, dynamic>>? channels,
  String repo = _repo,
  bool legacyGeneratedAt = false,
}) => jsonEncode({
  'repo': repo,
  if (legacyGeneratedAt) 'generated_at': reconciledAt,
  if (!legacyGeneratedAt) 'last_successful_sync_at': reconciledAt,
  'sync_status': syncStatus,
  'channels': channels ?? [_entry()],
});

MirrorReleaseResolver _resolver(
  List<http.Request> requests,
  String metadata, {
  Future<http.Response> Function(http.Request request)? artifact,
  DateTime? now,
  Set<String> disabledRepositories = const {},
  Set<String> disabledPlatforms = const {},
}) => MirrorReleaseResolver(
  client: MockClient((request) async {
    requests.add(request);
    if (request.url.path.endsWith('/channels.json')) {
      return http.Response(metadata, 200);
    }
    return artifact?.call(request) ?? http.Response.bytes(_bytes, 200);
  }),
  now: () => now ?? _now,
  disabledRepositories: disabledRepositories,
  disabledPlatforms: disabledPlatforms,
);

Future<MirrorReleaseDescriptor> _resolve(
  MirrorReleaseResolver resolver, {
  String repository = _repo,
  String sourceKind = 'github_release',
  String platform = '',
  String channel = 'stable',
  String? asset = _asset,
}) async {
  final descriptor = await resolver.resolve(
    repository: repository,
    sourceKind: sourceKind,
    platform: platform,
    channel: channel,
    asset: asset,
  );
  expect(descriptor, isNotNull);
  return descriptor!;
}

const _androidRepo = 'decentespresso/decaid';

Map<String, dynamic> _androidEntry({
  String channel = 'stable',
  String tag = 'v0.9.5',
  String? asset,
  String status = 'ok',
  String? pointer,
  String? url,
  String? sha256,
  int size = 4,
  String publishedAt = '2026-12-07T09:05:27Z',
  bool? prerelease,
}) {
  final resolvedAsset = asset ?? 'decaid-android-$tag.apk';
  return _entry(
    platform: 'android',
    channel: channel,
    status: status,
    tag: tag,
    asset: resolvedAsset,
    pointer: pointer ?? '$mirrorReleaseOrigin/$_androidRepo/android/$channel',
    url:
        url ??
        '$mirrorReleaseOrigin/$_androidRepo/releases/download/$tag/$resolvedAsset',
    sha256: sha256,
    size: size,
    publishedAt: publishedAt,
    prerelease: prerelease ?? tag.split('+').first.contains('-'),
  );
}

String _androidMetadata({
  String channel = 'stable',
  String tag = 'v0.9.5',
  String? asset,
  int size = 4,
  String status = 'ok',
  dynamic syncStatus = 'ok',
  dynamic reconciledAt = '2026-12-07T09:05:34Z',
  Map<String, dynamic>? entry,
}) => _metadata(
  repo: _androidRepo,
  syncStatus: syncStatus,
  reconciledAt: reconciledAt,
  channels: [
    entry ??
        _androidEntry(
          channel: channel,
          tag: tag,
          asset: asset,
          size: size,
          status: status,
        ),
  ],
);

MirrorReleaseResolver _androidResolver(
  List<http.Request> requests,
  String metadata, {
  bool fixture = true,
  Set<String> disabledRepositories = const {},
  Set<String> disabledPlatforms = const {},
}) => MirrorReleaseResolver(
  client: MockClient((request) async {
    requests.add(request);
    if (request.url.path.endsWith('/channels.json')) {
      return http.Response(metadata, 200);
    }
    return http.Response.bytes(_bytes, 200);
  }),
  now: () => _now,
  enableAndroidFixturePolicy: fixture,
  disabledRepositories: disabledRepositories,
  disabledPlatforms: disabledPlatforms,
);

class _TrackingClient extends http.BaseClient {
  _TrackingClient(this.delegate);
  final http.Client delegate;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    expect(closed, isFalse, reason: 'operations must not reuse closed clients');
    return delegate.send(request);
  }

  @override
  void close() {
    closed = true;
    delegate.close();
  }
}

void main() {
  test('stale successful reconciliation is rejected', () async {
    final resolver = _resolver(
      [],
      _metadata(reconciledAt: '2026-12-07T07:59:59Z'),
    );
    expect(
      await resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
      ),
      isNull,
      reason: 'MIRROR_FRESHNESS_GUARD',
    );
  });

  test('same-size wrong SHA256 is rejected without fallback', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(
      requests,
      _metadata(),
      artifact: (_) async => http.Response.bytes([4, 3, 2, 1], 200),
    );
    final descriptor = await _resolve(resolver);
    await expectLater(
      resolver.download(descriptor),
      throwsA(isA<MirrorArtifactIntegrityException>()),
      reason: 'MIRROR_INTEGRITY_GUARD',
    );
    expect(requests, hasLength(2));
  });

  for (final field in ['pointer', 'url']) {
    for (final traversal in ['.', '..', '%2e', '%2e%2e', '.%2E', '%2e.']) {
      test('raw path $field traversal $traversal is rejected', () async {
        final entry = _entry();
        final canonical = entry[field] as String;
        final slash = canonical.lastIndexOf('/');
        final prefix = canonical.substring(0, slash);
        final leaf = canonical.substring(slash + 1);
        final location = traversal == '.' || traversal.toLowerCase() == '%2e'
            ? '$prefix/$traversal/$leaf'
            : '$prefix/$leaf/$traversal/$leaf';
        expect(Uri.parse(location), Uri.parse(canonical));
        entry[field] = location;
        final requests = <http.Request>[];
        final resolver = _resolver(requests, _metadata(channels: [entry]));
        expect(
          await resolver.resolve(
            repository: _repo,
            sourceKind: 'github_release',
            platform: '',
            channel: 'stable',
          ),
          isNull,
          reason: 'MIRROR_RAW_PATH_GUARD: $field $location',
        );
        expect(requests, hasLength(1));
      });
    }
  }

  for (final traversal in ['.', '..', '%2e', '%2e%2e', '.%2E', '%2e.']) {
    for (final hop in ['mirror', 'github', 'relative CDN']) {
      test('raw path $hop redirect traversal $traversal is rejected', () async {
        const cdn =
            'https://release-assets.githubusercontent.com/assets/skin.zip';
        final requests = <http.Request>[];
        late MirrorReleaseDescriptor descriptor;
        final resolver = _resolver(
          requests,
          _metadata(),
          artifact: (request) async {
            final target = hop == 'mirror'
                ? descriptor.githubUrl
                : Uri.parse(cdn);
            final current = hop == 'mirror'
                ? descriptor.mirrorUrl
                : hop == 'github'
                ? descriptor.githubUrl
                : Uri.parse(cdn);
            if (request.url == current &&
                requests.where((seen) => seen.url == current).length == 1) {
              final path = hop == 'relative CDN'
                  ? 'skin.zip'
                  : target.toString();
              final slash = path.lastIndexOf('/');
              final prefix = path.substring(0, slash + 1);
              final leaf = path.substring(slash + 1);
              final location =
                  traversal == '.' || traversal.toLowerCase() == '%2e'
                  ? '$prefix$traversal/$leaf'
                  : '$prefix$leaf/$traversal/$leaf';
              expect(request.url.resolve(location), target);
              return http.Response('', 302, headers: {'location': location});
            }
            if (request.url == descriptor.mirrorUrl) {
              return http.Response(
                '',
                302,
                headers: {'location': descriptor.githubUrl.toString()},
              );
            }
            if (request.url == descriptor.githubUrl) {
              return http.Response('', 302, headers: {'location': cdn});
            }
            return http.Response.bytes(_bytes, 200);
          },
        );
        descriptor = await _resolve(resolver);
        await expectLater(
          resolver.download(descriptor),
          throwsA(isA<MirrorArtifactSecurityException>()),
          reason: 'MIRROR_RAW_PATH_GUARD: $hop $traversal',
        );
        expect(
          requests,
          hasLength(
            hop == 'mirror'
                ? 2
                : hop == 'github'
                ? 3
                : 4,
          ),
        );
      });
    }
  }

  for (final location in [
    'skin%2fother.zip',
    'skin%5Cother.zip',
    r'folder\skin.zip',
    'skin%.zip',
    'skin%2.zip',
    'skin%gg.zip',
  ]) {
    test('raw path malformed CDN redirect $location is rejected', () async {
      final requests = <http.Request>[];
      late MirrorReleaseDescriptor descriptor;
      final resolver = _resolver(
        requests,
        _metadata(),
        artifact: (request) async {
          if (request.url == descriptor.mirrorUrl) {
            return http.Response(
              '',
              302,
              headers: {'location': descriptor.githubUrl.toString()},
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.Response(
              '',
              302,
              headers: {
                'location':
                    'https://release-assets.githubusercontent.com/skin.zip',
              },
            );
          }
          if (requests.length == 4) {
            return http.Response('', 302, headers: {'location': location});
          }
          return http.Response.bytes(_bytes, 200);
        },
      );
      descriptor = await _resolve(resolver);
      await expectLater(
        resolver.download(descriptor),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );
      expect(requests, hasLength(4));
    });
  }

  test(
    'raw path canonical URLs and relative CDN query redirect remain valid',
    () async {
      final requests = <http.Request>[];
      late MirrorReleaseDescriptor descriptor;
      const cdn =
          'https://release-assets.githubusercontent.com/assets/skin.zip';
      final resolver = _resolver(
        requests,
        _metadata(),
        artifact: (request) async {
          if (request.url == descriptor.mirrorUrl) {
            return http.Response(
              '',
              302,
              headers: {'location': descriptor.githubUrl.toString()},
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.Response('', 302, headers: {'location': cdn});
          }
          if (!request.url.hasQuery) {
            return http.Response(
              '',
              302,
              headers: {
                'location': 'skin.zip?signature=encoded%2Fvalue&name=..%2e',
              },
            );
          }
          return http.Response.bytes(_bytes, 200);
        },
      );
      descriptor = await _resolve(resolver);
      expect(await resolver.download(descriptor), _bytes);
      expect(requests, hasLength(5));
    },
  );

  test('integrity failure gives actionable user advice', () {
    expect(
      remoteErrorReason(
        const MirrorArtifactIntegrityException('artifact SHA-256 mismatch'),
      ),
      allOf(contains('integrity'), contains('try again')),
    );
  });

  test('metadata total deadline includes delayed headers and slow drip', () {
    fakeAsync((time) {
      final pending = Completer<http.StreamedResponse>();
      var cancelled = false;
      var completed = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          cancelled = true;
          return Completer<void>().future;
        },
      );
      final resolver = MirrorReleaseResolver(
        client: MockClient.streaming((_, _) => pending.future),
        now: () => _now,
      );
      resolver
          .resolve(
            repository: _repo,
            sourceKind: 'github_release',
            platform: '',
            channel: 'stable',
          )
          .then((value) {
            expect(value, isNull);
            completed = true;
          });
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 10));
      pending.complete(http.StreamedResponse(body.stream, 200));
      time.flushMicrotasks();
      for (var i = 0; i < 5; i++) {
        body.add([32]);
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 1));
      }
      expect(
        completed,
        isTrue,
        reason: 'metadata must finish at total deadline',
      );
      expect(cancelled, isTrue);
    });
  });

  test('artifact total deadline cancels slow drip and pins fallback once', () {
    fakeAsync((time) {
      final pending = Completer<http.StreamedResponse>();
      final body = StreamController<List<int>>();
      var cancelled = false;
      body.onCancel = () {
        cancelled = true;
      };
      final requests = <http.BaseRequest>[];
      final resolver = MirrorReleaseResolver(
        now: () => _now,
        client: MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('channels.json')) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(_metadata())),
              200,
            );
          }
          if (request.url.host == 'fast.decentespresso.com') {
            return pending.future;
          }
          return http.StreamedResponse(Stream.value(_bytes), 200);
        }),
      );
      MirrorReleaseDescriptor? descriptor;
      resolver
          .resolve(
            repository: _repo,
            sourceKind: 'github_release',
            platform: '',
            channel: 'stable',
          )
          .then((value) {
            descriptor = value;
          });
      time.flushMicrotasks();
      expect(descriptor, isNotNull);
      MirrorArtifactResult? result;
      resolver.downloadWithSource(descriptor!).then((value) {
        result = value;
      });
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 20));
      pending.complete(http.StreamedResponse(body.stream, 200));
      time.flushMicrotasks();
      body.add([1]);
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 20));
      body.add([2]);
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 20));
      expect(cancelled, isTrue);
      expect(result?.bytes, _bytes);
      expect(result?.fromMirror, isFalse);
      expect(requests.map((request) => request.url), [
        Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
        descriptor!.mirrorUrl,
        descriptor!.githubUrl,
      ]);
      time.elapse(const Duration(minutes: 5));
      expect(requests, hasLength(3));
    });
  });

  test('freshness status and timestamp omissions fail closed', () async {
    final base = jsonDecode(_metadata()) as Map<String, dynamic>;
    final cases = <String, Map<String, dynamic>>{
      'missing sync status': {...base}..remove('sync_status'),
      'unknown sync status': {...base, 'sync_status': 'unknown'},
      'null sync status': {...base, 'sync_status': null},
      'missing successful timestamp': {...base}
        ..remove('last_successful_sync_at'),
      'invalid UTC calendar': {
        ...base,
        'last_successful_sync_at': '2026-02-30T09:00:00Z',
      },
      'non UTC': {
        ...base,
        'last_successful_sync_at': '2026-12-07T09:00:00+00:00',
      },
    };
    for (final entry in cases.entries) {
      final resolver = _resolver([], jsonEncode(entry.value));
      expect(
        await resolver.resolve(
          repository: _repo,
          sourceKind: 'github_release',
          platform: '',
          channel: 'stable',
        ),
        isNull,
        reason: entry.key,
      );
    }
  });

  test(
    'exact five-minute future skew is accepted but not one microsecond beyond',
    () async {
      await _resolve(
        _resolver([], _metadata(reconciledAt: '2026-12-07T10:05:00Z')),
      );
      final resolver = _resolver(
        [],
        _metadata(reconciledAt: '2026-12-07T10:05:00.000001Z'),
      );
      expect(
        await resolver.resolve(
          repository: _repo,
          sourceKind: 'github_release',
          platform: '',
          channel: 'stable',
        ),
        isNull,
      );
    },
  );

  test('unchanged release advances reconciliation then recovers after failure without cache refresh', () async {
    var metadata = _metadata();
    var status = 200;
    var now = _now;
    final resolver = MirrorReleaseResolver(
      now: () => now,
      client: MockClient((_) async => http.Response(metadata, status)),
    );
    final initial = await _resolve(resolver);
    now = now.add(const Duration(hours: 3));
    metadata = _metadata(reconciledAt: '2026-12-07T12:55:00Z');
    final unchanged = await _resolve(resolver);
    expect(unchanged.tag, initial.tag);
    expect(unchanged.reconciledAt.isAfter(initial.reconciledAt), isTrue);
    metadata = _metadata(
      syncStatus: 'error',
      reconciledAt: '2026-12-07T12:55:00Z',
    );
    expect(
      await resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
      ),
      isNull,
    );
    metadata = _metadata(reconciledAt: '2026-12-07T12:58:00Z');
    final recovered = await _resolve(resolver);
    expect(recovered.tag, initial.tag);
    status = 304;
    expect(
      await resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
      ),
      isNull,
      reason: 'HTTP304 cannot reuse a previously valid descriptor',
    );
    status = 200;
    metadata = _metadata(
      legacyGeneratedAt: true,
      reconciledAt: '2026-12-07T12:59:00Z',
    );
    expect(
      await resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
      ),
      isNull,
      reason: 'generated_at is not reconciliation',
    );
  });

  test('cross repository, platform, channel and unsafe metadata paths are rejected', () async {
    final cases = <String>[
      _metadata(repo: 'other/repository'),
      _metadata(channels: [_entry(platform: 'android')]),
      _metadata(channels: [_entry(channel: 'beta')]),
      for (final url in [
        'http://fast.decentespresso.com/$_repo/releases/download/$_tag/$_asset',
        'https://user@fast.decentespresso.com/$_repo/releases/download/$_tag/$_asset',
        'https://fast.decentespresso.com:444/$_repo/releases/download/$_tag/$_asset',
        'https://fast.decentespresso.com/$_repo/releases/download/$_tag/%2e%2e/$_asset',
        'https://fast.decentespresso.com/$_repo/releases/download/$_tag/$_asset?token=synthetic',
      ])
        _metadata(channels: [_entry(url: url)]),
    ];
    for (final metadata in cases) {
      expect(
        await _resolver([], metadata).resolve(
          repository: _repo,
          sourceKind: 'github_release',
          platform: '',
          channel: 'stable',
        ),
        isNull,
      );
    }
  });

  test(
    'full semver prerelease identifiers and build hyphens remain valid',
    () async {
      for (final tag in [
        'v1.2.3-rc.1+build-1.test',
        '1.2.3-0.alpha-x+001',
        'v1.2.3+build-1',
      ]) {
        final prerelease = tag.split('+').first.contains('-');
        final asset = 'streamline.js-$tag.zip';
        final descriptor = await _resolve(
          _resolver(
            [],
            _metadata(
              channels: [
                _entry(
                  channel: 'beta',
                  tag: tag,
                  asset: asset,
                  prerelease: prerelease,
                ),
              ],
            ),
          ),
          channel: 'beta',
          asset: null,
        );
        expect(descriptor.tag, tag);
        expect(descriptor.prerelease, prerelease);
      }
    },
  );

  test(
    'metadata HTTP error cancels never ending body within bounded cleanup',
    () {
      fakeAsync((time) {
        var cancelled = false;
        var completed = false;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
            return Completer<void>().future;
          },
        );
        final resolver = MirrorReleaseResolver(
          client: MockClient.streaming(
            (_, _) async => http.StreamedResponse(body.stream, 503),
          ),
        );
        resolver
            .resolve(
              repository: _repo,
              sourceKind: 'github_release',
              platform: '',
              channel: 'stable',
            )
            .then((value) {
              expect(value, isNull);
              completed = true;
            });
        time.flushMicrotasks();
        time.elapse(const Duration(milliseconds: 100));
        expect(cancelled, isTrue);
        expect(completed, isTrue);
      });
    },
  );

  test(
    'disposing the resolver cancels an outstanding metadata request',
    () async {
      final requests = <http.BaseRequest>[];
      final resolver = MirrorReleaseResolver(
        client: MockClient.streaming((request, _) {
          requests.add(request);
          return Completer<http.StreamedResponse>().future;
        }),
        now: () => _now,
      );
      final pending = resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
      );
      await Future<void>.delayed(Duration.zero);
      expect(requests, hasLength(1));
      resolver.dispose();

      expect(await pending.timeout(const Duration(seconds: 2)), isNull);
      expect(requests, hasLength(1));
    },
  );

  test('artifact header timeout cancels late mirror response and only pins fallback', () {
    fakeAsync((time) {
      final lateResponse = Completer<http.StreamedResponse>();
      final requests = <http.BaseRequest>[];
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          cancelled = true;
        },
      );
      final resolver = MirrorReleaseResolver(
        now: () => _now,
        client: MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('channels.json')) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(_metadata())),
              200,
            );
          }
          if (request.url.host == 'fast.decentespresso.com') {
            return lateResponse.future;
          }
          return http.StreamedResponse(Stream.value(_bytes), 200);
        }),
      );
      MirrorReleaseDescriptor? descriptor;
      resolver
          .resolve(
            repository: _repo,
            sourceKind: 'github_release',
            platform: '',
            channel: 'stable',
          )
          .then((value) {
            descriptor = value;
          });
      time.flushMicrotasks();
      MirrorArtifactResult? result;
      resolver.downloadWithSource(descriptor!).then((value) {
        result = value;
      });
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 30));
      expect(result?.fromMirror, isFalse);
      lateResponse.complete(
        http.StreamedResponse(
          body.stream,
          302,
          headers: {'location': descriptor!.githubUrl.toString()},
        ),
      );
      time.flushMicrotasks();
      expect(cancelled, isTrue);
      time.elapse(const Duration(minutes: 5));
      expect(requests, hasLength(3));
    });
  });

  test('default resolver closes each operation-owned client while injected clients stay caller-owned', () async {
    final clients = <_TrackingClient>[];
    http.Client create() {
      final client = _TrackingClient(
        MockClient(
          (request) async => request.url.path.endsWith('channels.json')
              ? http.Response(_metadata(), 200)
              : http.Response.bytes(_bytes, 200),
        ),
      );
      clients.add(client);
      return client;
    }

    await http.runWithClient(() async {
      final resolver = MirrorReleaseResolver(now: () => _now);
      final descriptor = await _resolve(resolver);
      expect(clients, hasLength(1));
      expect(clients.single.closed, isTrue);
      expect(await resolver.download(descriptor), _bytes);
      expect(clients, hasLength(2));
      expect(clients.last.closed, isTrue);
    }, create);
    final injected = create() as _TrackingClient;
    final resolver = MirrorReleaseResolver(client: injected, now: () => _now);
    final descriptor = await _resolve(resolver);
    expect(await resolver.download(descriptor), _bytes);
    resolver.dispose();
    expect(injected.closed, isFalse);
    injected.close();
  });

  test('resolves Streamline without GitHub API or artifact bytes', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(requests, _metadata());

    final descriptor = await _resolve(resolver);

    expect(descriptor.tag, _tag);
    expect(descriptor.asset, _asset);
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/$_repo/channels.json');
    expect(requests.single.headers['authorization'], isNull);
  });

  test(
    'default asset selection accepts an absent asset without widening policy',
    () async {
      final requests = <http.Request>[];
      final resolver = _resolver(requests, _metadata());
      final descriptor = await _resolve(resolver, asset: null);
      expect(descriptor.asset, _asset);
      expect(requests, hasLength(1));
    },
  );

  test('explicit custom asset is rejected before metadata fetch', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(requests, _metadata());
    final result = await resolver.resolve(
      repository: _repo,
      sourceKind: 'github_release',
      platform: '',
      channel: 'stable',
      asset: 'custom.zip',
    );
    expect(result, isNull);
    expect(requests, isEmpty);
  });

  test(
    'preserves caller selection semantics when beta selects stable',
    () async {
      final requests = <http.Request>[];
      final resolver = _resolver(
        requests,
        _metadata(channels: [_entry(channel: 'beta')]),
      );
      final descriptor = await _resolve(resolver, channel: 'beta', asset: null);

      expect(
        descriptor.requestedAsset,
        isNull,
        reason: 'preserve requested channel and asset semantics',
      );
      expect(
        descriptor.includePrerelease,
        isTrue,
        reason: 'preserve requested channel and asset semantics',
      );
      expect(
        descriptor.prerelease,
        isFalse,
        reason: 'preserve requested channel and asset semantics',
      );
    },
  );

  test('build metadata hyphens are not prerelease markers', () async {
    final tag = 'v0.2.38+build-1';
    final asset = 'streamline.js-$tag.zip';
    final requests = <http.Request>[];
    final resolver = _resolver(
      requests,
      _metadata(
        channels: [_entry(tag: tag, asset: asset)],
      ),
    );
    final descriptor = await _resolve(resolver, asset: asset);

    expect(
      descriptor.prerelease,
      isFalse,
      reason: 'preserve requested channel and asset semantics',
    );
  });

  test('beta accepts prerelease and uses the exact selected asset', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(
      requests,
      _metadata(
        channels: [
          _entry(
            channel: 'beta',
            tag: 'v0.2.39-beta.2',
            asset: 'streamline.js-v0.2.39-beta.2.zip',
            prerelease: true,
            url:
                'https://fast.decentespresso.com:443/$_repo/releases/download/v0.2.39-beta.2/streamline.js-v0.2.39-beta.2.zip',
          ),
        ],
      ),
    );

    final descriptor = await _resolve(
      resolver,
      channel: 'beta',
      asset: 'streamline.js-v0.2.39-beta.2.zip',
    );

    expect(descriptor.prerelease, isTrue);
    expect(descriptor.tag, 'v0.2.39-beta.2');
  });

  test('disabled, unlisted, differently cased, branch and arbitrary sources do not request mirror', () async {
    for (final request in [
      (
        repository: 'decentespresso/decaid',
        sourceKind: 'app release',
        platform: 'android',
        asset: 'decaid-android-v1.0.0.apk',
      ),
      (
        repository: 'Decentespresso/streamline-js',
        sourceKind: 'github_release',
        platform: '',
        asset: _asset,
      ),
      (
        repository: _repo,
        sourceKind: 'github_branch',
        platform: '',
        asset: _asset,
      ),
      (
        repository: 'example/other',
        sourceKind: 'github_release',
        platform: '',
        asset: 'other.zip',
      ),
    ]) {
      final requests = <http.Request>[];
      final resolver = _resolver(requests, _metadata());
      final result = await resolver.resolve(
        repository: request.repository,
        sourceKind: request.sourceKind,
        platform: request.platform,
        channel: 'stable',
        asset: request.asset,
      );
      expect(result, isNull);
      expect(requests, isEmpty);
    }

    final requests = <http.Request>[];
    final resolver = _resolver(
      requests,
      _metadata(),
      disabledRepositories: {_repo},
    );
    expect(
      await resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
        asset: _asset,
      ),
      isNull,
    );
    expect(requests, isEmpty);
  });

  test(
    'freshness requires ok status and authoritative reconciliation time',
    () async {
      for (final metadata in [
        _metadata(syncStatus: 'error'),
        _metadata(syncStatus: 'pending'),
        _metadata(syncStatus: 'paused'),
        _metadata(reconciledAt: '2026-12-07T07:59:59Z'),
        _metadata(reconciledAt: '2026-12-07T10:05:01Z'),
        _metadata(reconciledAt: null),
        _metadata(reconciledAt: 'not-a-time'),
        _metadata(legacyGeneratedAt: true),
      ]) {
        final requests = <http.Request>[];
        final resolver = _resolver(requests, metadata);
        expect(
          await resolver.resolve(
            repository: _repo,
            sourceKind: 'github_release',
            platform: '',
            channel: 'stable',
            asset: _asset,
          ),
          isNull,
        );
      }
    },
  );

  test(
    'freshness accepts the exact two-hour boundary and unchanged release',
    () async {
      final requests = <http.Request>[];
      final resolver = _resolver(
        requests,
        _metadata(reconciledAt: '2026-12-07T08:00:00Z'),
      );
      expect(
        await resolver.resolve(
          repository: _repo,
          sourceKind: 'github_release',
          platform: '',
          channel: 'stable',
          asset: _asset,
        ),
        isNotNull,
      );
    },
  );

  test('rejects duplicate, unavailable, malformed and cross-identity entries', () async {
    final cases = <String, List<Map<String, dynamic>>>{
      'duplicate': [_entry(), _entry()],
      'unavailable': [_entry(status: 'unavailable')],
      'wrong asset': [_entry(asset: 'other.zip')],
      'wrong tag': [_entry(tag: 'main')],
      'wrong pointer': [
        _entry(pointer: 'https://fast.decentespresso.com:443/other/stable'),
      ],
      'wrong url': [
        _entry(
          url:
              'https://fast.decentespresso.com:443/$_repo/releases/download/v0.2.37/$_asset',
        ),
      ],
      'stable prerelease': [_entry(prerelease: true)],
      'bad digest': [_entry(sha256: 'not-a-digest')],
      'invalid calendar date': [_entry(publishedAt: '2026-02-30T09:05:27Z')],
      'leading zero semver': [
        _entry(tag: 'v0.02.38', asset: 'streamline.js-v0.02.38.zip'),
      ],
      'bad size': [_entry(size: 0)],
      'path traversal': [
        _entry(
          url:
              'https://fast.decentespresso.com:443/$_repo/releases/download/v0.2.38/../$_asset',
        ),
      ],
    };
    for (final entry in cases.entries) {
      final requests = <http.Request>[];
      final resolver = _resolver(requests, _metadata(channels: entry.value));
      final result = await resolver.resolve(
        repository: _repo,
        sourceKind: 'github_release',
        platform: '',
        channel: 'stable',
        asset: _asset,
      );
      expect(result, isNull, reason: entry.key);
    }
  });

  test(
    'mirror transfer validates bytes and does not add GitHub auth',
    () async {
      final requests = <http.Request>[];
      final resolver = _resolver(requests, _metadata());
      final descriptor = await _resolve(resolver);

      final result = await resolver.downloadWithSource(descriptor);

      expect(result.bytes, _bytes);
      expect(result.fromMirror, isTrue);
      expect(requests, hasLength(2));
      expect(requests.last.url, descriptor.mirrorUrl);
      expect(
        requests.every((request) => request.headers['authorization'] == null),
        isTrue,
      );
      expect(
        requests.every(
          (request) => request.headers['user-agent']!.startsWith('Decaid/'),
        ),
        isTrue,
      );
    },
  );

  test('oversized HTTP503 mirror response falls back to the exact pinned GitHub artifact', () async {
    final requests = <http.BaseRequest>[];
    var cancelled = false;
    final body = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final mirrorUrl = Uri.parse(
      'https://fast.decentespresso.com:443/$_repo/releases/download/$_tag/$_asset',
    );
    final githubUrl = Uri.parse(
      'https://github.com:443/$_repo/releases/download/$_tag/$_asset',
    );
    final resolver = MirrorReleaseResolver(
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(_metadata())),
            200,
          );
        }
        if (request.url == mirrorUrl) {
          return http.StreamedResponse(
            body.stream,
            503,
            contentLength: _bytes.length + 1,
          );
        }
        if (request.url == githubUrl) {
          expect(
            cancelled,
            isTrue,
            reason: 'HTTP503 error body must be cancelled before exact GitHub fallback send',
          );
          return http.StreamedResponse(
            Stream.value(_bytes),
            200,
            contentLength: _bytes.length,
          );
        }
        throw StateError('unexpected fixture destination: ${request.url}');
      }),
      now: () => _now,
    );
    final descriptor = await _resolve(resolver);
    final result = await resolver.downloadWithSource(descriptor);

    expect(
      result.bytes,
      _bytes,
      reason: 'valid pinned fallback must install verified bytes',
    );
    expect(result.fromMirror, isFalse);
    expect(cancelled, isTrue);
    expect(requests.map((request) => request.url), [
      Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
      descriptor.mirrorUrl,
      descriptor.githubUrl,
    ], reason: 'oversized HTTP503 must cancel and use only the exact fallback');
  });

  test('oversized approved redirect body is cancelled before following its destination', () async {
    final requests = <http.BaseRequest>[];
    var cancelled = false;
    final body = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    late MirrorReleaseDescriptor descriptor;
    final resolver = MirrorReleaseResolver(
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(_metadata())),
            200,
          );
        }
        if (request.url == descriptor.mirrorUrl) {
          return http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': descriptor.githubUrl.toString()},
            contentLength: _bytes.length + 1,
          );
        }
        if (request.url == descriptor.githubUrl) {
          expect(
            cancelled,
            isTrue,
            reason: 'oversized redirect body must be cancelled before approved destination send',
          );
          return http.StreamedResponse(Stream.value(_bytes), 200);
        }
        throw StateError('unexpected fixture destination: ${request.url}');
      }),
      now: () => _now,
    );
    descriptor = await _resolve(resolver);
    final result = await resolver.downloadWithSource(descriptor);

    expect(result.bytes, _bytes);
    expect(result.fromMirror, isTrue);
    expect(
      cancelled,
      isTrue,
      reason: 'redirect body must be bounded and cancelled',
    );
    expect(requests.map((request) => request.url), [
      Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
      descriptor.mirrorUrl,
      descriptor.githubUrl,
    ]);
  });

  test('exhausted redirects with an oversized terminal body keep exact GitHub fallback', () async {
    final requests = <http.BaseRequest>[];
    final cdn = Uri.parse(
      'https://release-assets.githubusercontent.com:443/download?sig=synthetic',
    );
    final terminal = StreamController<List<int>>();
    var terminalCanceled = false;
    terminal.onCancel = () {
      terminalCanceled = true;
    };
    addTearDown(() {
      if (!terminal.isClosed) unawaited(terminal.close());
    });
    var githubRequests = 0;
    late MirrorReleaseDescriptor descriptor;
    final resolver = MirrorReleaseResolver(
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(_metadata())),
            200,
          );
        }
        if (request.url == descriptor.mirrorUrl) {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': descriptor.githubUrl.toString()},
          );
        }
        if (request.url == descriptor.githubUrl) {
          githubRequests++;
          if (githubRequests == 1) {
            return http.StreamedResponse(
              const Stream.empty(),
              302,
              headers: {'location': cdn.toString()},
            );
          }
          return http.StreamedResponse(
            Stream.value(_bytes),
            200,
            contentLength: _bytes.length,
          );
        }
        if (request.url == cdn) {
          if (requests.length == 7) {
            return http.StreamedResponse(
              terminal.stream,
              302,
              headers: {'location': cdn.toString()},
              contentLength: _bytes.length + 1,
            );
          }
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': cdn.toString()},
          );
        }
        throw StateError('unexpected fixture destination: ${request.url}');
      }),
      now: () => _now,
    );
    descriptor = await _resolve(resolver);

    final result = await resolver.downloadWithSource(descriptor);

    expect(result.bytes, _bytes);
    expect(result.fromMirror, isFalse);
    expect(terminalCanceled, isTrue);
    expect(requests, hasLength(8));
    expect(githubRequests, 2);
    expect(
      requests.where((request) => request.url == descriptor.githubUrl),
      hasLength(2),
    );
  });

  test(
    'ZIP oversized redirect headers keep baseline exact GitHub fallback',
    () async {
      final requests = <http.BaseRequest>[];
      var bodyCanceled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          bodyCanceled = true;
        },
      );
      addTearDown(() {
        if (!body.isClosed) unawaited(body.close());
      });
      late MirrorReleaseDescriptor descriptor;
      final resolver = MirrorReleaseResolver(
        client: MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(_metadata())),
              200,
            );
          }
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              302,
              headers: {
                'location': descriptor.githubUrl.toString(),
                'oversized': 'x' * (17 * 1024),
              },
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(_bytes),
              200,
              contentLength: _bytes.length,
            );
          }
          throw StateError('unexpected fixture destination: ${request.url}');
        }),
        now: () => _now,
      );
      descriptor = await _resolve(resolver);

      final result = await resolver.downloadWithSource(descriptor);

      expect(result.fromMirror, isFalse);
      expect(result.bytes, _bytes);
      expect(bodyCanceled, isTrue);
      expect(requests.map((request) => request.url), [
        Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
        descriptor.mirrorUrl,
        descriptor.githubUrl,
      ]);
    },
  );

  test('streaming oversized HTTP503 mirror response falls back without integrity classification', () async {
    final requests = <http.BaseRequest>[];
    final resolver = MirrorReleaseResolver(
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(_metadata())),
            200,
          );
        }
        if (request.url ==
            Uri.parse(
              'https://fast.decentespresso.com:443/$_repo/releases/download/$_tag/$_asset',
            )) {
          return http.StreamedResponse(
            Stream.fromIterable([
              _bytes,
              [99],
            ]),
            503,
          );
        }
        return http.StreamedResponse(Stream.value(_bytes), 200);
      }),
      now: () => _now,
    );
    final descriptor = await _resolve(resolver);
    final result = await resolver.downloadWithSource(descriptor);

    expect(
      result.bytes,
      _bytes,
      reason: 'streaming HTTP503 fallback must remain verified',
    );
    expect(result.fromMirror, isFalse);
    expect(requests.last.url, descriptor.githubUrl);
  });

  test('streaming oversized HTTP200 body is an integrity rejection without fallback', () async {
    final requests = <http.BaseRequest>[];
    final resolver = MirrorReleaseResolver(
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(_metadata())),
            200,
          );
        }
        if (request.url.path.contains('/releases/download/')) {
          return http.StreamedResponse(
            Stream.fromIterable([
              _bytes,
              [99],
            ]),
            200,
          );
        }
        throw StateError('unexpected fixture destination: ${request.url}');
      }),
      now: () => _now,
    );
    final descriptor = await _resolve(resolver);

    await expectLater(
      resolver.download(descriptor),
      throwsA(isA<MirrorArtifactIntegrityException>()),
      reason: 'streaming oversized 200 body is a hard integrity failure',
    );
    expect(requests.map((request) => request.url), [
      Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
      descriptor.mirrorUrl,
    ]);
  });

  test('known oversized content length is an integrity rejection', () async {
    final requests = <http.BaseRequest>[];
    final metadata = _metadata();
    final client = MockClient.streaming((request, body) async {
      requests.add(request);
      if (request.url.path.endsWith('/channels.json')) {
        final bytes = utf8.encode(metadata);
        return http.StreamedResponse(
          Stream.value(bytes),
          200,
          contentLength: bytes.length,
        );
      }
      return http.StreamedResponse(
        Stream.value(_bytes),
        200,
        contentLength: _bytes.length + 1,
      );
    });
    final resolver = MirrorReleaseResolver(client: client, now: () => _now);
    final descriptor = await _resolve(resolver);

    await expectLater(
      resolver.download(descriptor),
      throwsA(isA<MirrorArtifactIntegrityException>()),
      reason: 'oversized body is an integrity failure',
    );
    expect(requests.map((request) => request.url), [
      Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
      descriptor.mirrorUrl,
    ], reason: 'integrity rejection must not retry');
  });

  test('ordinary mirror transport failure falls back to the exact pinned GitHub URL', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(
      requests,
      _metadata(),
      artifact: (request) async {
        if (request.url.host == 'fast.decentespresso.com') {
          throw http.ClientException('offline');
        }
        return http.Response.bytes(_bytes, 200);
      },
    );
    final descriptor = await _resolve(resolver);

    final result = await resolver.downloadWithSource(descriptor);

    expect(result.bytes, _bytes);
    expect(result.fromMirror, isFalse);
    expect(requests.skip(1).map((request) => request.url), [
      descriptor.mirrorUrl,
      descriptor.githubUrl,
    ]);
  });

  test(
    'malformed mirror redirect Location falls back to the exact pinned ZIP',
    () async {
      final requests = <http.BaseRequest>[];
      var mirrorCanceled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          mirrorCanceled = true;
        },
      );
      addTearDown(() {
        if (!body.isClosed) unawaited(body.close());
      });
      late MirrorReleaseDescriptor descriptor;
      final resolver = MirrorReleaseResolver(
        now: () => _now,
        client: MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url.path.endsWith('/channels.json')) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(_metadata())),
              200,
            );
          }
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              302,
              headers: {'location': 'https://['},
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(_bytes),
              200,
              contentLength: _bytes.length,
            );
          }
          throw StateError('unexpected fixture destination: ${request.url}');
        }),
      );
      descriptor = await _resolve(resolver);

      final result = await resolver.downloadWithSource(descriptor);

      expect(result.fromMirror, isFalse);
      expect(result.bytes, _bytes);
      expect(mirrorCanceled, isTrue);
      expect(requests.map((request) => request.url), [
        Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
        descriptor.mirrorUrl,
        descriptor.githubUrl,
      ]);
    },
  );

  test('mirror to exact GitHub URL then CDN is accepted, including CDN query', () async {
    final requests = <http.Request>[];
    final cdn = Uri.parse(
      'https://release-assets.githubusercontent.com:443/download?sig=synthetic',
    );
    late MirrorReleaseDescriptor descriptor;
    final resolver = _resolver(
      requests,
      _metadata(),
      artifact: (request) async {
        if (request.url == descriptor.mirrorUrl) {
          return http.Response(
            '',
            302,
            headers: {'location': descriptor.githubUrl.toString()},
          );
        }
        if (request.url == descriptor.githubUrl) {
          return http.Response('', 302, headers: {'location': cdn.toString()});
        }
        return http.Response.bytes(_bytes, 200);
      },
    );
    descriptor = await _resolve(resolver);

    final result = await resolver.downloadWithSource(descriptor);

    expect(result.fromMirror, isTrue);
    expect(result.bytes, _bytes);
    expect(requests.skip(1).map((request) => request.url), [
      descriptor.mirrorUrl,
      descriptor.githubUrl,
      cdn,
    ]);
  });

  test(
    'integrity mismatch never falls back, including after a redirect',
    () async {
      for (final redirect in [false, true]) {
        final requests = <http.Request>[];
        late MirrorReleaseDescriptor descriptor;
        final resolver = _resolver(
          requests,
          _metadata(),
          artifact: (request) async {
            if (redirect && request.url == descriptor.mirrorUrl) {
              return http.Response(
                '',
                302,
                headers: {'location': descriptor.githubUrl.toString()},
              );
            }
            if (redirect && request.url == descriptor.githubUrl) {
              return http.Response(
                '',
                302,
                headers: {
                  'location': 'https://release-assets.githubusercontent.com:443/download?sig=synthetic',
                },
              );
            }
            if (redirect &&
                request.url.host == 'release-assets.githubusercontent.com') {
              return http.Response.bytes([9, 9], 200);
            }
            return http.Response.bytes([9, 9], 200);
          },
        );
        descriptor = await _resolve(resolver);
        await expectLater(
          resolver.download(descriptor),
          throwsA(isA<MirrorArtifactIntegrityException>()),
        );
        expect(
          requests.where((request) => request.url == descriptor.githubUrl),
          hasLength(redirect ? 1 : 0),
        );
      }
    },
  );

  test(
    'partial mirror stream may use exact fallback, but still verifies fallback',
    () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path.endsWith('/channels.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(_metadata())),
            200,
          );
        }
        if (request.url.host == 'fast.decentespresso.com') {
          return http.StreamedResponse(
            Stream<List<int>>.multi((controller) {
              controller.add([1]);
              controller.addError(StateError('connection lost'));
              controller.close();
            }),
            200,
          );
        }
        return http.StreamedResponse(
          Stream.value(_bytes),
          200,
          contentLength: _bytes.length,
        );
      });
      final resolver = MirrorReleaseResolver(client: client, now: () => _now);
      final descriptor = await _resolve(resolver);

      final result = await resolver.downloadWithSource(descriptor);

      expect(result.bytes, _bytes);
      expect(result.fromMirror, isFalse);
      expect(requests.map((request) => request.url), [
        Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
        descriptor.mirrorUrl,
        descriptor.githubUrl,
      ]);
    },
  );

  test('forged descriptor destinations are rejected before transfer', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(requests, _metadata());
    final descriptor = MirrorReleaseDescriptor(
      repository: _repo,
      sourceKind: 'github_release',
      platform: '',
      channel: 'stable',
      tag: _tag,
      asset: _asset,
      mirrorUrl: Uri.parse('https://evil.example:443/package.zip'),
      githubUrl: Uri.parse(
        'https://github.com/other/repo/releases/download/$_tag/$_asset',
      ),
      pointerUrl: Uri.parse(
        'https://fast.decentespresso.com:443/$_repo/stable',
      ),
      sha256: _sha,
      size: _bytes.length,
      publishedAt: _now,
      prerelease: false,
      body: '',
      reconciledAt: _now,
    );
    await expectLater(
      resolver.download(descriptor),
      throwsA(isA<MirrorArtifactSecurityException>()),
    );
    expect(requests, isEmpty);
  });

  test(
    'non-HTTPS and malformed artifact redirects reject without fallback',
    () async {
      for (final location in [
        'file:///tmp/skin.zip',
        'http://github.com/$_repo/releases/download/$_tag/$_asset',
        'https://user@github.com/$_repo/releases/download/$_tag/$_asset',
        'https://github.com:444/$_repo/releases/download/$_tag/$_asset',
        'https://release-assets.githubusercontent.com/download',
        'https://github.com/other/repo/releases/download/$_tag/$_asset',
      ]) {
        final requests = <http.Request>[];
        final resolver = _resolver(
          requests,
          _metadata(),
          artifact: (_) async =>
              http.Response('', 302, headers: {'location': location}),
        );
        final descriptor = await _resolve(resolver);
        await expectLater(
          resolver.download(descriptor),
          throwsA(isA<MirrorArtifactSecurityException>()),
          reason: location,
        );
        expect(requests, hasLength(2));
      }
    },
  );

  test('arbitrary HTTPS redirect is rejected without fallback', () async {
    final requests = <http.Request>[];
    final resolver = _resolver(
      requests,
      _metadata(),
      artifact: (request) async => http.Response(
        '',
        302,
        headers: {'location': 'https://evil.example:443/package.zip'},
      ),
    );
    final descriptor = await _resolve(resolver);

    await expectLater(
      resolver.download(descriptor),
      throwsA(isA<MirrorArtifactSecurityException>()),
      reason: 'MIRROR_REDIRECT_GUARD',
    );
    expect(
      requests.map((request) => request.url),
      [
        Uri.parse('https://fast.decentespresso.com:443/$_repo/channels.json'),
        descriptor.mirrorUrl,
      ],
      reason: 'forbidden redirect must be rejected before any destination send',
    );
    expect(
      requests.where((request) => request.url.host == 'evil.example'),
      isEmpty,
    );
  });

  group('Android fixture mirror policy', () {
    test(
      'Android is 256 MiB stream-only and ZIP stays enabled at 64 MiB buffered',
      () {
        expect(mirrorArtifactMaxBytes, 64 * 1024 * 1024);
        expect(mirrorApkArtifactMaxBytes, 256 * 1024 * 1024);
        final zip = mirrorReleasePolicies.singleWhere(
          (policy) => policy.repository == _repo,
        );
        expect(zip.enabled, isTrue);
        expect(zip.maxArtifactBytes, mirrorArtifactMaxBytes);
        expect(zip.streamOnly, isFalse);
        final android = mirrorReleasePolicies.singleWhere(
          (policy) =>
              policy.repository == _androidRepo && policy.platform == 'android',
        );
        expect(android.enabled, isFalse);
        expect(android.maxArtifactBytes, mirrorApkArtifactMaxBytes);
        expect(android.streamOnly, isTrue);
      },
    );

    test('production Android policy stays disabled for stable and beta without mirror requests', () async {
      for (final channel in ['stable', 'beta']) {
        final tag = channel == 'beta' ? 'v0.9.5-beta.2' : 'v0.9.5';
        final requests = <http.Request>[];
        final resolver = _androidResolver(
          requests,
          _androidMetadata(channel: channel, tag: tag),
          fixture: false,
        );
        expect(
          await resolver.resolve(
            repository: _androidRepo,
            sourceKind: 'app release',
            platform: 'android',
            channel: channel,
            asset: 'decaid-android-$tag.apk',
          ),
          isNull,
        );
        expect(requests, isEmpty);
      }
    });

    test('fixture opt-in resolves exact stable and beta APK candidates', () async {
      final cases = <(String, String, bool)>[
        ('stable', 'v0.9.5', false),
        ('beta', 'v0.9.5-beta.2', true),
      ];
      for (final (channel, tag, prerelease) in cases) {
        final asset = 'decaid-android-$tag.apk';
        final requests = <http.Request>[];
        final resolver = _androidResolver(
          requests,
          _androidMetadata(channel: channel, tag: tag),
        );
        final descriptor = await _resolve(
          resolver,
          repository: _androidRepo,
          sourceKind: 'app release',
          platform: 'android',
          channel: channel,
          asset: asset,
        );
        expect(descriptor.tag, tag);
        expect(descriptor.asset, asset);
        expect(descriptor.prerelease, prerelease);
        expect(descriptor.channel, channel);
        expect(descriptor.includePrerelease, channel == 'beta');
        expect(
          descriptor.mirrorUrl,
          Uri.parse(
            '$mirrorReleaseOrigin/$_androidRepo/releases/download/$tag/$asset',
          ),
        );
        expect(
          descriptor.githubUrl,
          Uri.parse(
            'https://github.com/$_androidRepo/releases/download/$tag/$asset',
          ),
        );
        expect(
          descriptor.pointerUrl,
          Uri.parse('$mirrorReleaseOrigin/$_androidRepo/android/$channel'),
        );
        expect(requests, hasLength(1));
        expect(
          requests.single.url,
          Uri.parse('$mirrorReleaseOrigin/$_androidRepo/channels.json'),
        );
        expect(requests.single.headers['authorization'], isNull);
        expect(
          requests.any((request) => request.url.host == 'api.github.com'),
          isFalse,
        );
      }
    });

    test('fixture opt-in does not widen disabled, other-platform or arbitrary policies', () async {
      final requests = <http.Request>[];
      final resolver = _androidResolver(requests, _metadata(), fixture: true);
      for (final request in [
        (
          repository: _androidRepo,
          sourceKind: 'app release',
          platform: 'windows-x64',
          asset: 'decaid-windows-x64-v1.0.0.zip',
        ),
        (
          repository: _androidRepo,
          sourceKind: 'app release',
          platform: 'macos',
          asset: 'decaid-macos-v1.0.0.zip',
        ),
        (
          repository: 'example/other',
          sourceKind: 'github_release',
          platform: 'android',
          asset: 'decaid-android-v1.0.0.apk',
        ),
      ]) {
        expect(
          await resolver.resolve(
            repository: request.repository,
            sourceKind: request.sourceKind,
            platform: request.platform,
            channel: 'stable',
            asset: request.asset,
          ),
          isNull,
        );
      }
      expect(requests, isEmpty);
      final disabledRequests = <http.Request>[];
      final disabled = _androidResolver(
        disabledRequests,
        _androidMetadata(),
        fixture: true,
        disabledPlatforms: {'android'},
      );
      expect(
        await disabled.resolve(
          repository: _androidRepo,
          sourceKind: 'app release',
          platform: 'android',
          channel: 'stable',
          asset: 'decaid-android-v0.9.5.apk',
        ),
        isNull,
      );
      expect(disabledRequests, isEmpty);
    });

    test(
      'fixture Android metadata failures return null for GitHub discovery',
      () async {
        for (final metadata in [
          _androidMetadata(syncStatus: 'error'),
          _androidMetadata(reconciledAt: '2026-12-07T07:59:59Z'),
          _androidMetadata(entry: _androidEntry(status: 'unavailable')),
          _androidMetadata(entry: _androidEntry(asset: 'other.apk')),
          '{"repo":"$_androidRepo"}',
        ]) {
          final requests = <http.Request>[];
          final resolver = _androidResolver(requests, metadata);
          expect(
            await resolver.resolve(
              repository: _androidRepo,
              sourceKind: 'app release',
              platform: 'android',
              channel: 'stable',
              asset: 'decaid-android-v0.9.5.apk',
            ),
            isNull,
          );
          expect(requests, hasLength(1));
        }
      },
    );

    test('consumer limits accept Android over 64 MiB up to 256 MiB and keep ZIP at 64 MiB', () async {
      const overZip = mirrorArtifactMaxBytes + 1;
      final androidRequests = <http.Request>[];
      final android = _androidResolver(
        androidRequests,
        _androidMetadata(size: overZip),
      );
      final descriptor = await _resolve(
        android,
        repository: _androidRepo,
        sourceKind: 'app release',
        platform: 'android',
        channel: 'stable',
        asset: 'decaid-android-v0.9.5.apk',
      );
      expect(descriptor.size, overZip);
      await expectLater(
        android.downloadWithSource(descriptor),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );
      expect(androidRequests, hasLength(1));

      final maxDescriptor = await _resolve(
        _androidResolver([], _androidMetadata(size: mirrorApkArtifactMaxBytes)),
        repository: _androidRepo,
        sourceKind: 'app release',
        platform: 'android',
        channel: 'stable',
        asset: 'decaid-android-v0.9.5.apk',
      );
      expect(maxDescriptor.size, mirrorApkArtifactMaxBytes);

      final overMaxRequests = <http.Request>[];
      expect(
        await _androidResolver(
          overMaxRequests,
          _androidMetadata(size: mirrorApkArtifactMaxBytes + 1),
        ).resolve(
          repository: _androidRepo,
          sourceKind: 'app release',
          platform: 'android',
          channel: 'stable',
          asset: 'decaid-android-v0.9.5.apk',
        ),
        isNull,
      );
      expect(overMaxRequests, hasLength(1));

      final zipRequests = <http.Request>[];
      final zip = _resolver(
        zipRequests,
        _metadata(channels: [_entry(size: overZip)]),
      );
      expect(
        await zip.resolve(
          repository: _repo,
          sourceKind: 'github_release',
          platform: '',
          channel: 'stable',
          asset: _asset,
        ),
        isNull,
      );
      expect(zipRequests, hasLength(1));
    });

    test(
      'oversized Android metadata is rejected within the metadata limit',
      () async {
        final valid = _androidMetadata();
        final padded = utf8.encode(valid.padRight(mirrorMetadataMaxBytes, ' '));
        expect(padded.length, mirrorMetadataMaxBytes);
        for (final declared in [true, false]) {
          var canceled = false;
          final body = StreamController<List<int>>();
          body.onCancel = () => canceled = true;
          addTearDown(() {
            if (!body.isClosed) unawaited(body.close());
          });
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (declared) {
              return http.StreamedResponse(
                body.stream,
                200,
                contentLength: mirrorMetadataMaxBytes + 1,
              );
            }
            return http.StreamedResponse(body.stream, 200);
          });
          final resolver = MirrorReleaseResolver(
            client: client,
            now: () => _now,
            enableAndroidFixturePolicy: true,
          );
          final pending = resolver.resolve(
            repository: _androidRepo,
            sourceKind: 'app release',
            platform: 'android',
            channel: 'stable',
            asset: 'decaid-android-v0.9.5.apk',
          );
          if (!declared) {
            body.add(padded);
            body.add(const [0x20]);
          }
          expect(await pending.timeout(const Duration(seconds: 2)), isNull);
          expect(requests, hasLength(1));
          expect(canceled, isTrue);
        }
      },
    );

    test('buffered downloads reject stream-only Android descriptors', () async {
      final requests = <http.Request>[];
      final resolver = _androidResolver(requests, _androidMetadata());
      final descriptor = await _resolve(
        resolver,
        repository: _androidRepo,
        sourceKind: 'app release',
        platform: 'android',
        channel: 'stable',
        asset: 'decaid-android-v0.9.5.apk',
      );
      await expectLater(
        resolver.downloadWithSource(descriptor),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );
      expect(requests, hasLength(1));
    });
  });
}
