import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/services/account/credential_store.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/github_request.dart';
import 'package:reaprime/src/services/mirror_release_resolver.dart';

final _now = DateTime.parse('2026-12-07T10:00:00Z');
const _repo = 'decentespresso/decaid';
const _tag = 'v0.9.5-beta.2';
const _sourceKind = 'app release';
const _platform = 'android';
final _payload = List<int>.generate(2048, (index) => index % 251);

String _sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

String _assetFor(String tag) => 'decaid-android-$tag.apk';

MirrorReleaseDescriptor _apkDescriptor({
  List<int>? bytes,
  String? sha256,
  int? size,
  String tag = _tag,
  String channel = 'beta',
  bool? prerelease,
  Uri? mirrorUrl,
  Uri? githubUrl,
}) {
  final payload = bytes ?? _payload;
  final asset = _assetFor(tag);
  final resolvedPrerelease = prerelease ?? tag.split('+').first.contains('-');
  return MirrorReleaseDescriptor(
    repository: _repo,
    sourceKind: _sourceKind,
    platform: _platform,
    channel: channel,
    tag: tag,
    asset: asset,
    mirrorUrl:
        mirrorUrl ??
        Uri.parse('$mirrorReleaseOrigin/$_repo/releases/download/$tag/$asset'),
    githubUrl:
        githubUrl ??
        Uri.parse('https://github.com/$_repo/releases/download/$tag/$asset'),
    pointerUrl: Uri.parse('$mirrorReleaseOrigin/$_repo/$_platform/$channel'),
    sha256: sha256 ?? _sha256Of(payload),
    size: size ?? payload.length,
    publishedAt: _now,
    prerelease: resolvedPrerelease,
    body: 'notes',
    reconciledAt: _now,
    requestedAsset: asset,
    includePrerelease: channel == 'beta',
  );
}

String _androidMetadataFor(
  List<int> bytes, {
  String channel = 'beta',
  String tag = _tag,
}) {
  final asset = _assetFor(tag);
  return jsonEncode({
    'repo': _repo,
    'last_successful_sync_at': '2026-12-07T09:05:34Z',
    'sync_status': 'ok',
    'channels': [
      {
        'platform': _platform,
        'channel': channel,
        'pointer': '$mirrorReleaseOrigin/$_repo/$_platform/$channel',
        'status': 'ok',
        'tag': tag,
        'asset': asset,
        'url': '$mirrorReleaseOrigin/$_repo/releases/download/$tag/$asset',
        'sha256': _sha256Of(bytes),
        'size': bytes.length,
        'published_at': '2026-12-07T09:05:27Z',
        'prerelease': tag.split('+').first.contains('-'),
        'body': 'notes',
      },
    ],
  });
}

MirrorReleaseResolver _resolver(
  http.Client client, {
  MirrorArtifactFileOperations? fileOperations,
}) => MirrorReleaseResolver(
  client: client,
  now: () => _now,
  enableAndroidFixturePolicy: true,
  artifactFileOperations: fileOperations,
);

final class _FakeFileOperations implements MirrorArtifactFileOperations {
  final files = <String, List<int>>{};
  final entityTypes = <String, FileSystemEntityType>{};
  final calls = <String>[];
  final opened = <String>[];
  final closed = <String>[];
  final writeLengths = <int>[];
  Future<void> Function(List<int> chunk)? onWrite;
  Object? openError;
  Object? flushError;
  Object? closeError;
  Object? renameError;
  Future<void>? typeBlock;
  Completer<void>? typeEntered;
  Future<void>? openBlock;
  Completer<void>? openEntered;
  Future<void>? flushBlock;
  Future<void>? closeBlock;
  Completer<void>? flushEntered;
  Completer<void>? closeEntered;
  Object? deleteError;
  int closeAttempts = 0;
  int closeOverlapAttempts = 0;
  int duplicateCloseAttempts = 0;

  @override
  Future<FileSystemEntityType> type(String path) async {
    calls.add('type:$path');
    final entered = typeEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final block = typeBlock;
    if (block != null) await block;
    final explicit = entityTypes[path];
    if (explicit != null) return explicit;
    return files.containsKey(path)
        ? FileSystemEntityType.file
        : FileSystemEntityType.notFound;
  }

  @override
  Future<MirrorArtifactSink> openPartial(String path) async {
    calls.add('open:$path');
    final entered = openEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final block = openBlock;
    if (block != null) await block;
    final error = openError;
    if (error != null) throw error;
    opened.add(path);
    final data = <int>[];
    files[path] = data;
    return _FakeSink(this, data, path);
  }

  @override
  void rename(String from, String to) {
    calls.add('rename:$from->$to');
    final error = renameError;
    if (error != null) throw error;
    final data = files.remove(from);
    if (data == null) {
      throw FileSystemException('missing partial file', from);
    }
    files[to] = data;
  }

  @override
  Future<void> deleteIfExists(String path) async {
    calls.add('delete:$path');
    final error = deleteError;
    if (error != null) throw error;
    files.remove(path);
  }
}

final class _FakeSink implements MirrorArtifactSink {
  _FakeSink(this._operations, this._data, this._path);

  final _FakeFileOperations _operations;
  final List<int> _data;
  final String _path;
  int _pendingOperations = 0;
  bool _closed = false;

  @override
  Future<void> write(List<int> chunk) async {
    if (_closed) throw StateError('sink is already closed');
    _operations.writeLengths.add(chunk.length);
    _pendingOperations++;
    try {
      final handler = _operations.onWrite;
      if (handler != null) await handler(chunk);
      _data.addAll(chunk);
    } finally {
      _pendingOperations--;
    }
  }

  @override
  Future<void> flush() async {
    if (_closed) throw StateError('sink is already closed');
    _operations.calls.add('flush');
    final entered = _operations.flushEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    _pendingOperations++;
    try {
      final block = _operations.flushBlock;
      if (block != null) await block;
      final error = _operations.flushError;
      if (error != null) throw error;
    } finally {
      _pendingOperations--;
    }
  }

  @override
  Future<void> close() async {
    _operations.calls.add('close');
    _operations.closeAttempts++;
    if (_pendingOperations > 0) {
      _operations.closeOverlapAttempts++;
      throw StateError('close while a write or flush is pending');
    }
    if (_closed) {
      _operations.duplicateCloseAttempts++;
      throw StateError('sink is already closed');
    }
    final entered = _operations.closeEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final block = _operations.closeBlock;
    if (block != null) await block;
    final error = _operations.closeError;
    if (error != null) throw error;
    _closed = true;
    _operations.closed.add(_path);
  }
}

Future<void> _settleEventQueue([int turns = 20]) async {
  for (var index = 0; index < turns; index++) {
    await Future<void>.delayed(Duration.zero);
  }
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest event) {
    value = event;
  }

  @override
  void close() {}
}

final class _SyntheticCredentialStore implements CredentialStore {
  String? _value;

  @override
  Future<String?> read({required String key}) async => _value;

  @override
  Future<void> write({required String key, required String value}) async {
    _value = value;
  }

  @override
  Future<void> delete({required String key}) async {
    _value = null;
  }
}

Stream<List<int>> _dripStream({
  required Duration interval,
  required int chunks,
  required List<int> chunk,
  void Function()? onCancel,
}) {
  late final StreamController<List<int>> controller;
  Timer? timer;
  var sent = 0;
  controller = StreamController<List<int>>(
    onListen: () {
      timer = Timer.periodic(interval, (periodic) {
        if (sent >= chunks) {
          periodic.cancel();
          unawaited(controller.close());
          return;
        }
        controller.add(chunk);
        sent++;
      });
    },
    onCancel: () {
      timer?.cancel();
      onCancel?.call();
    },
  );
  return controller.stream;
}

void main() {
  group('streamed APK transfer', () {
    test(
      'streams more than 64 MiB with incremental digest and progress',
      () async {
        final directory = Directory.systemTemp.createTempSync(
          'mirror_apk_large',
        );
        addTearDown(() {
          if (directory.existsSync()) directory.deleteSync(recursive: true);
        });
        const chunkSize = 1024 * 1024;
        const chunkCount = (64 * 1024 * 1024) ~/ chunkSize;
        const extra = 4096;
        const total = chunkCount * chunkSize + extra;
        final chunk = Uint8List.fromList(
          List<int>.generate(chunkSize, (index) => index & 0xff),
        );
        final tail = Uint8List.fromList(
          List<int>.generate(extra, (index) => (index * 7) & 0xff),
        );
        final digestSink = _DigestSink();
        final digestInput = sha256.startChunkedConversion(digestSink);
        for (var index = 0; index < chunkCount; index++) {
          digestInput.add(chunk);
        }
        digestInput.add(tail);
        digestInput.close();
        final expected = digestSink.value.toString();
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          final chunks = <List<int>>[...List.filled(chunkCount, chunk), tail];
          return http.StreamedResponse(
            Stream.fromIterable(chunks),
            200,
            contentLength: total,
          );
        });
        final resolver = _resolver(client);
        final descriptor = _apkDescriptor(
          sha256: expected,
          size: total,
          tag: 'v0.9.5',
          channel: 'stable',
          prerelease: false,
        );
        final destination = '${directory.path}/update_0.9.5.apk';
        final progress = <double>[];

        final result = await resolver.downloadApkToFile(
          descriptor,
          destinationPath: destination,
          onProgress: progress.add,
        );

        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
        expect(result.path, destination);
        expect(result.bytes, total);
        expect(result.sha256, expected);
        expect(result.fromMirror, isTrue);
        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);
        for (var index = 1; index < progress.length; index++) {
          expect(progress[index], greaterThanOrEqualTo(progress[index - 1]));
        }
        final file = File(destination);
        expect(file.lengthSync(), total);
        final fileDigest = await sha256.bind(file.openRead()).first;
        expect(fileDigest.toString(), expected);
        expect(directory.listSync().map((entity) => entity.uri).toSet(), {
          file.uri,
        });
      },
    );

    test(
      'applies real backpressure and reports progress before publishing',
      () async {
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final payload = <int>[1, 2, 3, 4, 5, 6];
        final descriptor = _apkDescriptor(bytes: payload);
        final body = StreamController<List<int>>();
        final listened = Completer<void>();
        body.onListen = () => listened.complete();
        final firstWriteStarted = Completer<void>();
        final releaseFirstWrite = Completer<void>();
        operations.onWrite = (chunk) async {
          if (chunk.length == 2) {
            firstWriteStarted.complete();
            await releaseFirstWrite.future;
          }
        };
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          return http.StreamedResponse(
            body.stream,
            200,
            contentLength: payload.length,
          );
        });
        final resolver = _resolver(client, fileOperations: operations);
        final progress = <double>[];

        final pending = resolver.downloadApkToFile(
          descriptor,
          destinationPath: destination,
          onProgress: progress.add,
        );
        await listened.future;
        body.add([1, 2]);
        await firstWriteStarted.future;

        expect(body.isPaused, isTrue);
        expect(progress, isEmpty);
        expect(operations.writeLengths, [2]);
        expect(operations.files[operations.opened.single], isEmpty);
        expect(operations.files.containsKey(destination), isFalse);

        body.add([3, 4, 5, 6]);
        final closed = body.close();
        await Future<void>.value();
        expect(operations.writeLengths, [2]);
        expect(progress, isEmpty);

        releaseFirstWrite.complete();
        final result = await pending;
        await closed;

        expect(operations.writeLengths, [2, 4]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
        expect(result.path, destination);
        expect(result.bytes, payload.length);
        expect(progress, [2 / 6, 1.0]);
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
      },
    );

    test(
      'integrity failures remove partial files and never fall back',
      () async {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final destination = '/cache/update.apk';
        final cases = <String, http.StreamedResponse Function()>{
          'same-size wrong digest': () => http.StreamedResponse(
            Stream.value([4, 3, 2, 1]),
            200,
            contentLength: 4,
          ),
          'truncated body': () => http.StreamedResponse(
            Stream.value([1, 2]),
            200,
            contentLength: 2,
          ),
          'streamed oversize': () => http.StreamedResponse(
            Stream.fromIterable([
              [1, 2],
              [3, 4, 5],
            ]),
            200,
          ),
          'declared oversize': () => http.StreamedResponse(
            Stream.value([1, 2, 3, 4, 5]),
            200,
            contentLength: 5,
          ),
        };
        for (final entry in cases.entries) {
          final operations = _FakeFileOperations();
          operations.files[destination] = [9];
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            return entry.value();
          });
          final resolver = _resolver(client, fileOperations: operations);

          await expectLater(
            resolver.downloadApkToFile(
              descriptor,
              destinationPath: destination,
            ),
            throwsA(isA<MirrorArtifactIntegrityException>()),
            reason: entry.key,
          );
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
          ], reason: entry.key);
          expect(operations.files.keys, [destination], reason: entry.key);
          expect(operations.files[destination], [9], reason: entry.key);
        }
      },
    );

    test(
      'ordinary mirror transport error falls back to the exact GitHub artifact',
      () async {
        final operations = _FakeFileOperations();
        final payload = _payload;
        final descriptor = _apkDescriptor(bytes: payload);
        final destination = '/cache/update.apk';
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            throw http.ClientException('offline', request.url);
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        final progress = <double>[];

        final result = await resolver.downloadApkToFile(
          descriptor,
          destinationPath: destination,
          onProgress: progress.add,
        );

        expect(result.fromMirror, isFalse);
        expect(result.path, destination);
        expect(result.bytes, payload.length);
        expect(result.sha256, descriptor.sha256);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
        expect(progress.last, 1.0);
      },
    );

    test(
      'non-200 mirror error body is canceled before exact GitHub fallback',
      () async {
        final operations = _FakeFileOperations();
        final payload = _payload;
        final descriptor = _apkDescriptor(bytes: payload);
        final destination = '/cache/update.apk';
        final body = StreamController<List<int>>();
        var canceled = false;
        body.onCancel = () => canceled = true;
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              503,
              contentLength: payload.length + 1,
            );
          }
          if (request.url == descriptor.githubUrl) {
            expect(
              canceled,
              isTrue,
              reason: 'error body must be canceled before fallback send',
            );
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        addTearDown(body.close);

        final result = await resolver.downloadApkToFile(
          descriptor,
          destinationPath: destination,
        );

        expect(result.fromMirror, isFalse);
        expect(canceled, isTrue);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
      },
    );

    test(
      'interrupted mirror stream falls back and cleans its partial file',
      () async {
        final operations = _FakeFileOperations();
        final payload = _payload;
        final descriptor = _apkDescriptor(bytes: payload);
        final destination = '/cache/update.apk';
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              Stream<List<int>>.multi((controller) {
                controller.add([1]);
                controller.addError(StateError('connection lost'));
                controller.close();
              }),
              200,
            );
          }
          if (request.url == descriptor.githubUrl) {
            final mirrorPartial = operations.opened.first;
            expect(
              operations.files.containsKey(mirrorPartial),
              isFalse,
              reason: 'mirror partial must be removed before fallback send',
            );
            expect(operations.closed, [
              mirrorPartial,
            ], reason: 'mirror sink must be closed before fallback send');
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        final result = await resolver.downloadApkToFile(
          descriptor,
          destinationPath: destination,
        );

        expect(result.fromMirror, isFalse);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.opened, hasLength(2));
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
      },
    );

    test(
      'transport error with failed partial cleanup suppresses fallback',
      () async {
        final operations = _FakeFileOperations();
        final payload = _payload;
        final descriptor = _apkDescriptor(bytes: payload);
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        operations.deleteError = const FileSystemException('cleanup failed');
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              Stream<List<int>>.multi((controller) {
                controller.add([1]);
                controller.addError(StateError('connection lost'));
                controller.close();
              }),
              200,
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(isA<FileSystemException>()),
        );
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
        expect(operations.files[destination], [9]);
        expect(
          operations.files.keys.any((key) => key.endsWith('.part')),
          isTrue,
          reason: 'failed cleanup retains the unique partial for the owner',
        );
      },
    );

    test(
      'transport error with failed sink close cleanup suppresses fallback',
      () async {
        final operations = _FakeFileOperations();
        final payload = _payload;
        final descriptor = _apkDescriptor(bytes: payload);
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        operations.closeError = const FileSystemException('close failed');
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              Stream<List<int>>.multi((controller) {
                controller.add([1]);
                controller.addError(StateError('connection lost'));
                controller.close();
              }),
              200,
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(isA<FileSystemException>()),
        );
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
        expect(operations.closeAttempts, 1);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], [9]);
      },
    );

    test(
      'a failed exact GitHub fallback propagates without another retry',
      () async {
        final operations = _FakeFileOperations();
        final descriptor = _apkDescriptor();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            throw http.ClientException('mirror down', request.url);
          }
          if (request.url == descriptor.githubUrl) {
            throw http.ClientException('github down', request.url);
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(
            isA<http.ClientException>().having(
              (error) => error.message,
              'message',
              'github down',
            ),
          ),
        );
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], [9]);
      },
    );

    test('mirror to GitHub to CDN redirect streams verified bytes', () async {
      final operations = _FakeFileOperations();
      final payload = _payload;
      final descriptor = _apkDescriptor(bytes: payload);
      final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/download?sig=synthetic',
      );
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url == descriptor.mirrorUrl) {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': descriptor.githubUrl.toString()},
          );
        }
        if (request.url == descriptor.githubUrl) {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': cdn.toString()},
          );
        }
        if (request.url == cdn) {
          return http.StreamedResponse(
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        }
        throw StateError('unexpected destination ${request.url}');
      });
      final resolver = _resolver(client, fileOperations: operations);

      final result = await resolver.downloadApkToFile(
        descriptor,
        destinationPath: '/cache/update.apk',
      );

      expect(result.fromMirror, isTrue);
      expect(result.sha256, descriptor.sha256);
      expect(requests.map((request) => request.url), [
        descriptor.mirrorUrl,
        descriptor.githubUrl,
        cdn,
      ]);
      expect(operations.files.keys, ['/cache/update.apk']);
      expect(operations.files['/cache/update.apk'], payload);
    });

    test(
      'invalid redirects and forged descriptors fail closed before fallback',
      () async {
        final descriptor = _apkDescriptor();
        final operations = _FakeFileOperations();
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': 'https://evil.example:443/update.apk'},
          );
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(
            _apkDescriptor(
              mirrorUrl: Uri.parse('https://evil.example:443/update.apk'),
            ),
            destinationPath: '/cache/update.apk',
          ),
          throwsA(isA<MirrorArtifactSecurityException>()),
        );
        expect(requests, isEmpty);
        expect(operations.calls, isEmpty);

        await expectLater(
          resolver.downloadApkToFile(
            _apkDescriptor(size: mirrorApkArtifactMaxBytes + 1),
            destinationPath: '/cache/update.apk',
          ),
          throwsA(isA<MirrorArtifactSecurityException>()),
        );
        expect(requests, isEmpty);
        expect(operations.calls, isEmpty);

        operations.entityTypes['/cache/directory'] =
            FileSystemEntityType.directory;
        await expectLater(
          resolver.downloadApkToFile(
            descriptor,
            destinationPath: '/cache/directory',
          ),
          throwsA(isA<MirrorArtifactSecurityException>()),
        );
        expect(requests, isEmpty);
        expect(operations.opened, isEmpty);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: ''),
          throwsA(isA<MirrorArtifactSecurityException>()),
        );
        expect(requests, isEmpty);
      },
    );

    test('unsafe artifact redirect destinations fail closed', () async {
      final asset = _assetFor(_tag);
      for (final location in [
        'https://evil.example:443/update.apk',
        'http://github.com/$_repo/releases/download/$_tag/$asset',
        'file:///tmp/update.apk',
        'https://github.com:444/$_repo/releases/download/$_tag/$asset',
        'https://user@github.com/$_repo/releases/download/$_tag/$asset',
        'https://fast.decentespresso.com:443/$_repo/releases/download/$_tag/%2e%2e/$asset',
        'https://fast.decentespresso.com:443/$_repo/releases/download/$_tag/../$asset',
        'https://github.com/other/repo/releases/download/$_tag/$asset',
      ]) {
        final operations = _FakeFileOperations();
        final descriptor = _apkDescriptor();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': location},
          );
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(isA<MirrorArtifactSecurityException>()),
          reason: location,
        );
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
        ], reason: location);
        expect(operations.files.keys, [destination], reason: location);
        expect(operations.files[destination], [9], reason: location);
      }
    });

    test('initial invalid redirect with oversized headers fails closed without fallback', () async {
      final operations = _FakeFileOperations();
      final descriptor = _apkDescriptor();
      final destination = '/cache/update.apk';
      operations.files[destination] = [9];
      var canceled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          canceled = true;
        },
      );
      addTearDown(() {
        if (!body.isClosed) unawaited(body.close());
      });
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        return http.StreamedResponse(
          body.stream,
          302,
          headers: {
            'location': 'https://evil.example:443/update.apk',
            'oversized': 'x' * (17 * 1024),
          },
        );
      });
      final resolver = _resolver(client, fileOperations: operations);

      await expectLater(
        resolver.downloadApkToFile(descriptor, destinationPath: destination),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );
      expect(canceled, isTrue);
      expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
      expect(operations.files.keys, [destination]);
      expect(operations.files[destination], [9]);
    });

    test('exhausted redirects with oversized terminal headers fail closed without fallback', () async {
      final payload = <int>[1, 2, 3, 4];
      final descriptor = _apkDescriptor(bytes: payload);
      final operations = _FakeFileOperations();
      final destination = '/cache/update.apk';
      operations.files[destination] = [9];
      final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/download?sig=synthetic',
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
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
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
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        }
        if (request.url == cdn) {
          if (requests.length == 6) {
            return http.StreamedResponse(
              terminal.stream,
              302,
              headers: {
                'location': cdn.toString(),
                'oversized': 'y' * (17 * 1024),
              },
              contentLength: descriptor.size + 1,
            );
          }
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': cdn.toString()},
          );
        }
        throw StateError('unexpected destination ${request.url}');
      });
      final resolver = _resolver(client, fileOperations: operations);

      await expectLater(
        resolver.downloadApkToFile(descriptor, destinationPath: destination),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );
      expect(terminalCanceled, isTrue);
      expect(requests, hasLength(6));
      expect(githubRequests, 1);
      expect(operations.files.keys, [destination]);
      expect(operations.files[destination], [9]);
    });

    test('oversized HTTP 503 headers remain an ordinary transport failure with exact fallback', () async {
      final payload = _payload;
      final descriptor = _apkDescriptor(bytes: payload);
      final operations = _FakeFileOperations();
      final destination = '/cache/update.apk';
      operations.files[destination] = [9];
      var bodyCanceled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          bodyCanceled = true;
        },
      );
      addTearDown(() {
        if (!body.isClosed) unawaited(body.close());
      });
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url == descriptor.mirrorUrl) {
          return http.StreamedResponse(
            body.stream,
            503,
            headers: {'oversized': 'z' * (17 * 1024)},
            contentLength: payload.length + 1,
          );
        }
        if (request.url == descriptor.githubUrl) {
          return http.StreamedResponse(
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        }
        throw StateError('unexpected destination ${request.url}');
      });
      final resolver = _resolver(client, fileOperations: operations);

      final result = await resolver.downloadApkToFile(
        descriptor,
        destinationPath: destination,
      );

      expect(result.fromMirror, isFalse);
      expect(bodyCanceled, isTrue);
      expect(requests.map((request) => request.url), [
        descriptor.mirrorUrl,
        descriptor.githubUrl,
      ]);
      expect(operations.files.keys, [destination]);
      expect(operations.files[destination], payload);
    });

    test('local filesystem and progress failures never fall back', () async {
      final payload = _payload;
      final destination = '/cache/update.apk';
      final scenarios =
          <(String, void Function(_FakeFileOperations), bool, int)>[
            (
              'open',
              (operations) => operations.openError = const FileSystemException(
                'No space left on device',
              ),
              false,
              0,
            ),
            (
              'write',
              (operations) => operations.onWrite = (_) async =>
                  throw const FileSystemException('No space left on device'),
              false,
              1,
            ),
            (
              'flush',
              (operations) => operations.flushError = const FileSystemException(
                'disk flush failed',
              ),
              false,
              1,
            ),
            (
              'close',
              (operations) => operations.closeError = const FileSystemException(
                'disk close failed',
              ),
              false,
              1,
            ),
            (
              'rename',
              (operations) => operations.renameError =
                  const FileSystemException('rename failed'),
              false,
              1,
            ),
            ('progress', (operations) {}, true, 1),
          ];
      for (final (name, setup, failProgress, expectedRequests) in scenarios) {
        final operations = _FakeFileOperations();
        operations.files[destination] = [9];
        setup(operations);
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          return http.StreamedResponse(
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        });
        final resolver = _resolver(client, fileOperations: operations);
        Object? captured;
        try {
          await resolver.downloadApkToFile(
            _apkDescriptor(bytes: payload),
            destinationPath: destination,
            onProgress: failProgress
                ? (_) => throw StateError('cancelled')
                : null,
          );
        } catch (error) {
          captured = error;
        }
        expect(
          captured,
          anyOf(isA<FileSystemException>(), isA<StateError>()),
          reason: name,
        );
        expect(requests, hasLength(expectedRequests), reason: name);
        expect(
          requests.where((request) => request.url.host == 'github.com'),
          isEmpty,
          reason: name,
        );
        expect(operations.files.keys, [destination], reason: name);
        expect(operations.files[destination], [9], reason: name);
      }
    });

    test('idle timeout is not reset by empty chunks', () {
      fakeAsync((time) {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final body = StreamController<List<int>>();
        final listened = Completer<void>();
        body.onListen = () => listened.complete();
        var mirrorCanceled = false;
        body.onCancel = () {
          mirrorCanceled = true;
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              200,
              contentLength: payload.length,
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        MirrorApkTransferResult? result;
        Object? failure;
        resolver
            .downloadApkToFile(descriptor, destinationPath: destination)
            .then<void>(
              (value) {
                result = value;
              },
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        expect(listened.isCompleted, isTrue);
        body.add([1]);
        time.flushMicrotasks();
        for (var index = 0; index < 3; index++) {
          time.elapse(const Duration(seconds: 9));
          body.add(const []);
          time.flushMicrotasks();
        }
        expect(result, isNull);
        expect(failure, isNull);
        time.elapse(const Duration(seconds: 3));
        time.flushMicrotasks();
        expect(mirrorCanceled, isTrue);
        expect(failure, isNull);
        expect(result, isNotNull);
        expect(result!.fromMirror, isFalse);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
      });
    });

    for (final stage in ['write', 'flush', 'close']) {
      test(
        'a stalled sink $stage is bounded by the total deadline without fallback',
        () {
          fakeAsync((time) {
            final payload = <int>[1, 2, 3, 4];
            final descriptor = _apkDescriptor(bytes: payload);
            final operations = _FakeFileOperations();
            final destination = '/cache/update.apk';
            operations.files[destination] = [9];
            final block = Completer<void>();
            final entered = Completer<void>();
            switch (stage) {
              case 'write':
                operations.onWrite = (_) async {
                  if (!entered.isCompleted) entered.complete();
                  await block.future;
                };
              case 'flush':
                operations.flushEntered = entered;
                operations.flushBlock = block.future;
              case 'close':
                operations.closeEntered = entered;
                operations.closeBlock = block.future;
            }
            addTearDown(() {
              if (!block.isCompleted) block.complete();
            });
            final requests = <http.BaseRequest>[];
            final client = MockClient.streaming((request, _) async {
              requests.add(request);
              if (request.url == descriptor.mirrorUrl) {
                return http.StreamedResponse(
                  Stream.value(payload),
                  200,
                  contentLength: payload.length,
                );
              }
              if (request.url == descriptor.githubUrl) {
                return http.StreamedResponse(
                  Stream.value(payload),
                  200,
                  contentLength: payload.length,
                );
              }
              throw StateError('unexpected destination ${request.url}');
            });
            final resolver = _resolver(client, fileOperations: operations);
            MirrorApkTransferResult? result;
            Object? failure;
            resolver
                .downloadApkToFile(descriptor, destinationPath: destination)
                .then<void>(
                  (value) {
                    result = value;
                  },
                  onError: (Object error) {
                    failure = error;
                  },
                );
            time.flushMicrotasks();
            expect(entered.isCompleted, isTrue, reason: stage);
            time.elapse(const Duration(minutes: 20));
            time.flushMicrotasks();
            expect(result, isNull, reason: stage);
            expect(failure, isA<TimeoutException>(), reason: stage);
            expect(requests.map((request) => request.url), [
              descriptor.mirrorUrl,
            ], reason: stage);
            expect(operations.files[destination], [9], reason: stage);
            expect(
              operations.closeAttempts,
              stage == 'close' ? 1 : 0,
              reason: stage,
            );
            expect(
              operations.calls.where((call) => call.startsWith('rename:')),
              isEmpty,
              reason: stage,
            );
            block.complete();
            time.flushMicrotasks();
            time.flushMicrotasks();
            expect(operations.files.keys, [destination], reason: stage);
            expect(operations.closeAttempts, 1, reason: stage);
            expect(operations.closeOverlapAttempts, 0, reason: stage);
            expect(operations.duplicateCloseAttempts, 0, reason: stage);
            expect(operations.closed, [
              operations.opened.single,
            ], reason: stage);
          });
        },
      );

      test(
        'cancellation during a stalled sink $stage rejects without late publication or fallback',
        () async {
          final payload = <int>[1, 2, 3, 4];
          final descriptor = _apkDescriptor(bytes: payload);
          final operations = _FakeFileOperations();
          final destination = '/cache/update.apk';
          operations.files[destination] = [9];
          final block = Completer<void>();
          final entered = Completer<void>();
          switch (stage) {
            case 'write':
              operations.onWrite = (_) async {
                if (!entered.isCompleted) entered.complete();
                await block.future;
              };
            case 'flush':
              operations.flushEntered = entered;
              operations.flushBlock = block.future;
            case 'close':
              operations.closeEntered = entered;
              operations.closeBlock = block.future;
          }
          addTearDown(() {
            if (!block.isCompleted) block.complete();
          });
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return http.StreamedResponse(
                Stream.value(payload),
                200,
                contentLength: payload.length,
              );
            }
            if (request.url == descriptor.githubUrl) {
              return http.StreamedResponse(
                Stream.value(payload),
                200,
                contentLength: payload.length,
              );
            }
            throw StateError('unexpected destination ${request.url}');
          });
          final resolver = _resolver(client, fileOperations: operations);
          final cancel = Completer<void>();
          final pending = resolver.downloadApkToFile(
            descriptor,
            destinationPath: destination,
            abortTrigger: cancel.future,
          );
          await entered.future;
          cancel.complete();

          final error = await pending
              .then<Object?>((_) => null, onError: (Object error) => error)
              .timeout(const Duration(seconds: 2));

          expect(error, isA<MirrorApkTransferCancelledException>());
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
          ]);
          expect(operations.files[destination], [9]);
          expect(
            operations.closeAttempts,
            stage == 'close' ? 1 : 0,
            reason: stage,
          );
          expect(
            operations.calls.where((call) => call.startsWith('rename:')),
            isEmpty,
          );
          block.complete();
          await _settleEventQueue();
          expect(operations.files.keys, [destination]);
          expect(operations.files[destination], [9]);
          expect(operations.closeAttempts, 1, reason: stage);
          expect(operations.closeOverlapAttempts, 0, reason: stage);
          expect(operations.duplicateCloseAttempts, 0, reason: stage);
          expect(operations.closed, [operations.opened.single], reason: stage);
          expect(
            operations.calls.where((call) => call.startsWith('rename:')),
            isEmpty,
          );
        },
      );
    }

    test(
      'a late sink write error after cancellation still closes the handle once',
      () async {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        final block = Completer<void>();
        final entered = Completer<void>();
        operations.onWrite = (_) async {
          if (!entered.isCompleted) entered.complete();
          await block.future;
          throw const FileSystemException('late write failed');
        };
        addTearDown(() {
          if (!block.isCompleted) block.complete();
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          return http.StreamedResponse(
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        });
        final resolver = _resolver(client, fileOperations: operations);
        final cancel = Completer<void>();
        final pending = resolver.downloadApkToFile(
          descriptor,
          destinationPath: destination,
          abortTrigger: cancel.future,
        );
        await entered.future;
        cancel.complete();

        final error = await pending
            .then<Object?>((_) => null, onError: (Object error) => error)
            .timeout(const Duration(seconds: 2));

        expect(error, isA<MirrorApkTransferCancelledException>());
        expect(operations.closeAttempts, 0);
        block.complete();
        await _settleEventQueue();
        expect(operations.closeAttempts, 1);
        expect(operations.closeOverlapAttempts, 0);
        expect(operations.duplicateCloseAttempts, 0);
        expect(operations.closed, [operations.opened.single]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], [9]);
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
      },
    );

    test(
      'cancellation during destination inspection is prompt without a transfer',
      () async {
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        operations.typeEntered = Completer<void>();
        final typeGate = Completer<void>();
        operations.typeBlock = typeGate.future;
        addTearDown(() {
          if (!typeGate.isCompleted) typeGate.complete();
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        final cancel = Completer<void>();
        final pending = resolver.downloadApkToFile(
          _apkDescriptor(),
          destinationPath: destination,
          abortTrigger: cancel.future,
        );
        await operations.typeEntered!.future;
        cancel.complete();

        final error = await pending
            .then<Object?>((_) => null, onError: (Object error) => error)
            .timeout(const Duration(seconds: 2));

        expect(error, isA<MirrorApkTransferCancelledException>());
        expect(requests, isEmpty);
        expect(operations.opened, isEmpty);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], [9]);
      },
    );

    test('destination inspection is bounded by the attempt deadline', () {
      fakeAsync((time) {
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        operations.typeEntered = Completer<void>();
        final typeGate = Completer<void>();
        operations.typeBlock = typeGate.future;
        addTearDown(() {
          if (!typeGate.isCompleted) typeGate.complete();
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        Object? failure;
        resolver
            .downloadApkToFile(_apkDescriptor(), destinationPath: destination)
            .then<void>((_) {}, onError: (Object error) => failure = error);
        time.flushMicrotasks();
        expect(operations.typeEntered!.isCompleted, isTrue);
        time.elapse(const Duration(minutes: 20));
        time.flushMicrotasks();

        expect(failure, isA<TimeoutException>());
        expect(requests, isEmpty);
        expect(operations.opened, isEmpty);
        expect(operations.files.keys, [destination]);
        typeGate.complete();
        time.flushMicrotasks();
      });
    });

    test(
      'cancellation during open owns and cleans the late partial file',
      () async {
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        operations.openEntered = Completer<void>();
        final openGate = Completer<void>();
        operations.openBlock = openGate.future;
        addTearDown(() {
          if (!openGate.isCompleted) openGate.complete();
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        final cancel = Completer<void>();
        final pending = resolver.downloadApkToFile(
          _apkDescriptor(),
          destinationPath: destination,
          abortTrigger: cancel.future,
        );
        await operations.openEntered!.future;
        cancel.complete();

        final error = await pending
            .then<Object?>((_) => null, onError: (Object error) => error)
            .timeout(const Duration(seconds: 2));

        expect(error, isA<MirrorApkTransferCancelledException>());
        expect(requests, isEmpty);
        expect(operations.files.keys, [destination]);
        openGate.complete();
        await _settleEventQueue();

        expect(operations.opened, hasLength(1));
        expect(operations.closed, contains(operations.opened.single));
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], [9]);
        expect(
          operations.calls.where((call) => call.startsWith('rename:')),
          isEmpty,
        );
      },
    );

    test('open timeout owns and cleans the late partial file', () {
      fakeAsync((time) {
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        operations.openEntered = Completer<void>();
        final openGate = Completer<void>();
        operations.openBlock = openGate.future;
        addTearDown(() {
          if (!openGate.isCompleted) openGate.complete();
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        Object? failure;
        resolver
            .downloadApkToFile(_apkDescriptor(), destinationPath: destination)
            .then<void>((_) {}, onError: (Object error) => failure = error);
        time.flushMicrotasks();
        expect(operations.openEntered!.isCompleted, isTrue);
        time.elapse(const Duration(minutes: 20));
        time.flushMicrotasks();

        expect(failure, isA<TimeoutException>());
        expect(requests, isEmpty);
        expect(operations.files.keys, [destination]);
        openGate.complete();
        for (var index = 0; index < 5; index++) {
          time.flushMicrotasks();
        }

        expect(operations.opened, hasLength(1));
        expect(operations.closed, contains(operations.opened.single));
        expect(operations.files.keys, [destination]);
        expect(
          operations.calls.where((call) => call.startsWith('rename:')),
          isEmpty,
        );
      });
    });

    test('cancellation while close is pending prevents publication and closes once', () async {
      final operations = _FakeFileOperations();
      final payload = <int>[1, 2, 3, 4];
      final descriptor = _apkDescriptor(bytes: payload);
      final destination = '/cache/update.apk';
      operations.files[destination] = [9];
      final closeGate = Completer<void>();
      operations.closeEntered = Completer<void>();
      operations.closeBlock = closeGate.future;
      addTearDown(() {
        if (!closeGate.isCompleted) closeGate.complete();
      });
      final cancel = Completer<void>();
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url == descriptor.mirrorUrl) {
          return http.StreamedResponse(
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        }
        throw StateError('unexpected destination ${request.url}');
      });
      final resolver = _resolver(client, fileOperations: operations);
      final pending = resolver.downloadApkToFile(
        descriptor,
        destinationPath: destination,
        abortTrigger: cancel.future,
      );
      await operations.closeEntered!.future;
      cancel.complete();

      final error = await pending
          .then<Object?>((_) => null, onError: (Object error) => error)
          .timeout(const Duration(seconds: 2));

      expect(error, isA<MirrorApkTransferCancelledException>());
      closeGate.complete();
      await _settleEventQueue();
      expect(operations.files.keys, [destination]);
      expect(operations.files[destination], [9]);
      expect(operations.closeAttempts, 1);
      expect(operations.closeOverlapAttempts, 0);
      expect(operations.closed, [operations.opened.single]);
      expect(
        operations.calls.where((call) => call.startsWith('rename:')),
        isEmpty,
      );
      expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
    });

    test(
      'publication deadline before commit reports timeout without publishing',
      () {
        fakeAsync((time) {
          final operations = _FakeFileOperations();
          final payload = <int>[1, 2, 3, 4];
          final descriptor = _apkDescriptor(bytes: payload);
          final destination = '/cache/update.apk';
          operations.files[destination] = [9];
          final closeGate = Completer<void>();
          operations.closeEntered = Completer<void>();
          operations.closeBlock = closeGate.future;
          addTearDown(() {
            if (!closeGate.isCompleted) closeGate.complete();
          });
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return http.StreamedResponse(
                Stream.value(payload),
                200,
                contentLength: payload.length,
              );
            }
            throw StateError('unexpected destination ${request.url}');
          });
          final resolver = _resolver(client, fileOperations: operations);
          MirrorApkTransferResult? result;
          Object? failure;
          resolver
              .downloadApkToFile(descriptor, destinationPath: destination)
              .then<void>(
                (value) => result = value,
                onError: (Object error) => failure = error,
              );
          time.flushMicrotasks();
          expect(operations.closeEntered!.isCompleted, isTrue);
          time.elapse(const Duration(minutes: 20));
          time.flushMicrotasks();

          expect(result, isNull);
          expect(failure, isA<TimeoutException>());
          expect(operations.files[destination], [9]);
          expect(
            operations.calls.where((call) => call.startsWith('rename:')),
            isEmpty,
          );
          closeGate.complete();
          time.flushMicrotasks();
          time.flushMicrotasks();
          expect(result, isNull);
          expect(operations.files.keys, [destination]);
          expect(operations.files[destination], [9]);
          expect(operations.closeAttempts, 1);
          expect(operations.closeOverlapAttempts, 0);
          expect(operations.closed, [operations.opened.single]);
          expect(
            operations.calls.where((call) => call.startsWith('rename:')),
            isEmpty,
          );
        });
      },
    );

    test(
      'open and stalled headers share the attempt deadline and bound the retry',
      () {
        fakeAsync((time) {
          final operations = _FakeFileOperations();
          final payload = <int>[1, 2, 3, 4];
          final descriptor = _apkDescriptor(bytes: payload);
          final destination = '/cache/update.apk';
          operations.files[destination] = [9];
          operations.openEntered = Completer<void>();
          final openGate = Completer<void>();
          operations.openBlock = openGate.future;
          addTearDown(() {
            if (!openGate.isCompleted) openGate.complete();
          });
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return Completer<http.StreamedResponse>().future;
            }
            if (request.url == descriptor.githubUrl) {
              return http.StreamedResponse(
                Stream.value(payload),
                200,
                contentLength: payload.length,
              );
            }
            throw StateError('unexpected destination ${request.url}');
          });
          final resolver = _resolver(client, fileOperations: operations);
          MirrorApkTransferResult? result;
          Object? failure;
          resolver
              .downloadApkToFile(descriptor, destinationPath: destination)
              .then<void>(
                (value) => result = value,
                onError: (Object error) => failure = error,
              );
          time.flushMicrotasks();
          expect(operations.openEntered!.isCompleted, isTrue);
          time.elapse(const Duration(minutes: 19, seconds: 59));
          openGate.complete();
          time.flushMicrotasks();
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
          ]);
          time.elapse(const Duration(seconds: 1));
          for (var index = 0; index < 10; index++) {
            time.flushMicrotasks();
          }

          expect(failure, isNull);
          expect(result, isNotNull);
          expect(result!.fromMirror, isFalse);
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
            descriptor.githubUrl,
          ]);
          expect(operations.files.keys, [destination]);
          expect(operations.files[destination], payload);
        });
      },
    );

    test(
      'exact GitHub fallback rejects a same-size wrong-digest artifact',
      () async {
        final operations = _FakeFileOperations();
        final payload = _payload;
        final descriptor = _apkDescriptor(bytes: payload);
        final wrong = List<int>.generate(
          payload.length,
          (index) => (payload[index] ^ 0xff) & 0xff,
        );
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            throw http.ClientException('offline', request.url);
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(wrong),
              200,
              contentLength: wrong.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(isA<MirrorArtifactIntegrityException>()),
        );
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], [9]);
      },
    );

    test(
      'malformed Location rejects without fallback and cancels the mirror body',
      () async {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        var canceled = false;
        final body = StreamController<List<int>>(
          onCancel: () {
            canceled = true;
          },
        );
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              302,
              headers: {'location': 'https://['},
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(isA<MirrorArtifactSecurityException>()),
        );
        expect(canceled, isTrue);
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
        expect(operations.files[destination], [9]);
        expect(operations.files.keys, [destination]);
      },
    );

    for (final (name, location) in <(String, String?)>[
      ('missing', null),
      ('blank', ''),
    ]) {
      test(
        '$name redirect Location rejects the APK without fallback and cancels the mirror body',
        () async {
          final payload = <int>[1, 2, 3, 4];
          final descriptor = _apkDescriptor(bytes: payload);
          final operations = _FakeFileOperations();
          final destination = '/cache/update.apk';
          operations.files[destination] = [9];
          var canceled = false;
          final body = StreamController<List<int>>(
            onCancel: () {
              canceled = true;
            },
          );
          addTearDown(() {
            if (!body.isClosed) unawaited(body.close());
          });
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return http.StreamedResponse(
                body.stream,
                302,
                headers: {'location': ?location},
              );
            }
            if (request.url == descriptor.githubUrl) {
              return http.StreamedResponse(
                Stream.value(payload),
                200,
                contentLength: payload.length,
              );
            }
            throw StateError('unexpected destination ${request.url}');
          });
          final resolver = _resolver(client, fileOperations: operations);

          await expectLater(
            resolver.downloadApkToFile(
              descriptor,
              destinationPath: destination,
            ),
            throwsA(isA<MirrorArtifactSecurityException>()),
          );
          expect(canceled, isTrue, reason: name);
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
          ], reason: name);
          expect(operations.files[destination], [9], reason: name);
          expect(operations.files.keys, [destination], reason: name);
        },
      );
    }

    test('exhausted redirects with an oversized terminal body reject without fallback', () async {
      final payload = <int>[1, 2, 3, 4];
      final descriptor = _apkDescriptor(bytes: payload);
      final operations = _FakeFileOperations();
      final destination = '/cache/update.apk';
      operations.files[destination] = [9];
      final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/download?sig=synthetic',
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
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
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
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        }
        if (request.url == cdn) {
          if (requests.length == 6) {
            return http.StreamedResponse(
              terminal.stream,
              302,
              headers: {'location': cdn.toString()},
              contentLength: descriptor.size + 1,
            );
          }
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': cdn.toString()},
          );
        }
        throw StateError('unexpected destination ${request.url}');
      });
      final resolver = _resolver(client, fileOperations: operations);

      await expectLater(
        resolver.downloadApkToFile(descriptor, destinationPath: destination),
        throwsA(isA<MirrorArtifactSecurityException>()),
      );
      expect(terminalCanceled, isTrue);
      expect(requests, hasLength(6));
      expect(
        requests.where((request) => request.url == descriptor.githubUrl),
        hasLength(1),
      );
      expect(operations.files.keys, [destination]);
      expect(operations.files[destination], [9]);
    });

    test(
      'exhausted redirects reject without fallback and cancel the final body',
      () async {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        operations.files[destination] = [9];
        final cdn = Uri.parse(
          'https://release-assets.githubusercontent.com/download?sig=synthetic',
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
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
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
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          if (request.url == cdn) {
            if (requests.length == 6) {
              return http.StreamedResponse(
                terminal.stream,
                302,
                headers: {'location': cdn.toString()},
              );
            }
            return http.StreamedResponse(
              const Stream.empty(),
              302,
              headers: {'location': cdn.toString()},
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);

        await expectLater(
          resolver.downloadApkToFile(descriptor, destinationPath: destination),
          throwsA(isA<MirrorArtifactSecurityException>()),
        );
        expect(terminalCanceled, isTrue);
        expect(requests, hasLength(6));
        expect(
          requests.where((request) => request.url == descriptor.githubUrl),
          hasLength(1),
        );
        expect(operations.files[destination], [9]);
        expect(operations.files.keys, [destination]);
      },
    );

    test(
      '30 second idle timeout cancels a stalled body and retries GitHub once',
      () {
        fakeAsync((time) {
          final payload = <int>[1, 2, 3, 4];
          final descriptor = _apkDescriptor(bytes: payload);
          final operations = _FakeFileOperations();
          final destination = '/cache/update.apk';
          final body = StreamController<List<int>>();
          final listened = Completer<void>();
          body.onListen = () => listened.complete();
          var canceled = false;
          body.onCancel = () => canceled = true;
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return http.StreamedResponse(
                body.stream,
                200,
                contentLength: payload.length,
              );
            }
            if (request.url == descriptor.githubUrl) {
              return http.StreamedResponse(
                Stream.value(payload),
                200,
                contentLength: payload.length,
              );
            }
            throw StateError('unexpected destination ${request.url}');
          });
          final resolver = _resolver(client, fileOperations: operations);
          final progress = <double>[];
          MirrorApkTransferResult? result;
          Object? failure;
          resolver
              .downloadApkToFile(
                descriptor,
                destinationPath: destination,
                onProgress: progress.add,
              )
              .then<void>(
                (value) {
                  result = value;
                },
                onError: (Object error) {
                  failure = error;
                },
              );
          time.flushMicrotasks();
          expect(listened.isCompleted, isTrue);
          time.elapse(const Duration(seconds: 29));
          time.flushMicrotasks();
          expect(result, isNull);
          expect(failure, isNull);
          time.elapse(const Duration(seconds: 1));
          time.flushMicrotasks();
          expect(failure, isNull);
          expect(result, isNotNull);
          expect(canceled, isTrue);
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
            descriptor.githubUrl,
          ]);
          expect(result!.fromMirror, isFalse);
          expect(operations.files.keys, [destination]);
          expect(operations.files[destination], payload);
          expect(progress.last, 1.0);
          unawaited(body.close());
        });
      },
    );

    test('idle timeout resets on each chunk', () {
      fakeAsync((time) {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final body = StreamController<List<int>>();
        final listened = Completer<void>();
        body.onListen = () => listened.complete();
        var canceled = false;
        body.onCancel = () => canceled = true;
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected fallback ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        MirrorApkTransferResult? result;
        Object? failure;
        resolver
            .downloadApkToFile(descriptor, destinationPath: destination)
            .then<void>(
              (value) {
                result = value;
              },
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        expect(listened.isCompleted, isTrue);
        body.add([1]);
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 29));
        time.flushMicrotasks();
        expect(result, isNull);
        expect(canceled, isFalse);
        body.add([2]);
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 29));
        time.flushMicrotasks();
        expect(result, isNull);
        expect(canceled, isFalse);
        body.add([3, 4]);
        unawaited(body.close());
        time.flushMicrotasks();
        expect(failure, isNull);
        expect(result, isNotNull);
        expect(result!.fromMirror, isTrue);
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
      });
    });

    test('idle timeout cleanup is bounded when body cancellation stalls', () {
      fakeAsync((time) {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final body = StreamController<List<int>>();
        final listened = Completer<void>();
        body.onListen = () => listened.complete();
        var canceled = false;
        body.onCancel = () {
          canceled = true;
          return Completer<void>().future;
        };
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              200,
              contentLength: payload.length,
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        MirrorApkTransferResult? result;
        Object? failure;
        resolver
            .downloadApkToFile(descriptor, destinationPath: destination)
            .then<void>(
              (value) {
                result = value;
              },
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        expect(listened.isCompleted, isTrue);
        time.elapse(const Duration(seconds: 30));
        time.flushMicrotasks();
        expect(result, isNull);
        expect(canceled, isTrue);
        time.elapse(const Duration(milliseconds: 200));
        time.flushMicrotasks();
        expect(failure, isNull);
        expect(result, isNotNull);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files.keys, [destination]);
        expect(operations.files[destination], payload);
        unawaited(body.close());
      });
    });

    test(
      'wall clock rollback cannot extend the attempt or fallback total budget',
      () {
        fakeAsync((time) {
          final operations = _FakeFileOperations();
          final payload = List<int>.filled(100, 0);
          final descriptor = _apkDescriptor(bytes: payload);
          final destination = '/cache/update.apk';
          operations.files[destination] = [9];
          operations.openEntered = Completer<void>();
          final openGate = Completer<void>();
          operations.openBlock = openGate.future;
          addTearDown(() {
            if (!openGate.isCompleted) openGate.complete();
          });
          final mirrorPending = Completer<http.StreamedResponse>();
          var fallbackCanceled = false;
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return mirrorPending.future;
            }
            if (request.url == descriptor.githubUrl) {
              return http.StreamedResponse(
                _dripStream(
                  interval: const Duration(seconds: 25),
                  chunks: 1000,
                  chunk: [0],
                  onCancel: () => fallbackCanceled = true,
                ),
                200,
                contentLength: payload.length,
              );
            }
            throw StateError('unexpected destination ${request.url}');
          });
          var wallOffset = Duration.zero;
          final wall = Clock(() => _now.add(time.elapsed - wallOffset));
          withClock(wall, () {
            final resolver = _resolver(client, fileOperations: operations);
            MirrorApkTransferResult? result;
            Object? failure;
            resolver
                .downloadApkToFile(descriptor, destinationPath: destination)
                .then<void>(
                  (value) {
                    result = value;
                  },
                  onError: (Object error) {
                    failure = error;
                  },
                );
            time.flushMicrotasks();
            expect(operations.openEntered!.isCompleted, isTrue);
            time.elapse(const Duration(minutes: 19, seconds: 59));
            wallOffset += const Duration(minutes: 1);
            openGate.complete();
            time.flushMicrotasks();
            expect(requests.map((request) => request.url), [
              descriptor.mirrorUrl,
            ]);
            time.elapse(const Duration(seconds: 1));
            time.flushMicrotasks();
            expect(result, isNull);
            expect(failure, isNull);
            expect(requests.map((request) => request.url), [
              descriptor.mirrorUrl,
              descriptor.githubUrl,
            ]);
            time.elapse(const Duration(minutes: 19, seconds: 59));
            time.flushMicrotasks();
            expect(result, isNull);
            expect(failure, isNull);
            wallOffset += const Duration(minutes: 30);
            time.elapse(const Duration(seconds: 1));
            time.flushMicrotasks();
            expect(result, isNull);
            expect(failure, isA<TimeoutException>());
            expect(fallbackCanceled, isTrue);
            expect(requests.map((request) => request.url), [
              descriptor.mirrorUrl,
              descriptor.githubUrl,
            ]);
            expect(operations.files[destination], [9]);
            expect(
              operations.calls.where((call) => call.startsWith('rename:')),
              isEmpty,
            );
          });
          mirrorPending.complete(
            http.StreamedResponse(const Stream.empty(), 503),
          );
          time.flushMicrotasks();
        });
      },
    );

    test('wall clock rollback cannot extend the stream idle timeout', () {
      fakeAsync((time) {
        final payload = <int>[1, 2, 3, 4];
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final body = StreamController<List<int>>();
        final listened = Completer<void>();
        body.onListen = () => listened.complete();
        var canceled = false;
        body.onCancel = () {
          canceled = true;
        };
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              200,
              contentLength: payload.length,
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        var wallOffset = Duration.zero;
        final wall = Clock(() => _now.add(time.elapsed - wallOffset));
        withClock(wall, () {
          final resolver = _resolver(client, fileOperations: operations);
          MirrorApkTransferResult? result;
          Object? failure;
          resolver
              .downloadApkToFile(descriptor, destinationPath: destination)
              .then<void>(
                (value) {
                  result = value;
                },
                onError: (Object error) {
                  failure = error;
                },
              );
          time.flushMicrotasks();
          expect(listened.isCompleted, isTrue);
          time.elapse(const Duration(seconds: 29));
          wallOffset += const Duration(minutes: 1);
          time.elapse(const Duration(seconds: 1));
          time.flushMicrotasks();
          expect(canceled, isTrue);
          expect(failure, isNull);
          expect(result?.fromMirror, isFalse);
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
            descriptor.githubUrl,
          ]);
          expect(operations.files[destination], payload);
        });
        unawaited(body.close());
      });
    });

    test('20 minute attempt deadline bounds slow drip and fallback gets its own deadline', () {
      fakeAsync((time) {
        final payload = List<int>.filled(100, 0);
        final descriptor = _apkDescriptor(bytes: payload);
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        var mirrorCanceled = false;
        var githubCanceled = false;
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              _dripStream(
                interval: const Duration(seconds: 25),
                chunks: 1000,
                chunk: [0],
                onCancel: () => mirrorCanceled = true,
              ),
              200,
              contentLength: payload.length,
            );
          }
          if (request.url == descriptor.githubUrl) {
            return http.StreamedResponse(
              _dripStream(
                interval: const Duration(seconds: 25),
                chunks: 1000,
                chunk: [0],
                onCancel: () => githubCanceled = true,
              ),
              200,
              contentLength: payload.length,
            );
          }
          throw StateError('unexpected destination ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        MirrorApkTransferResult? result;
        Object? failure;
        resolver
            .downloadApkToFile(descriptor, destinationPath: destination)
            .then<void>(
              (value) {
                result = value;
              },
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        time.elapse(const Duration(minutes: 20));
        time.flushMicrotasks();
        expect(result, isNull);
        expect(failure, isNull);
        expect(mirrorCanceled, isTrue);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        time.elapse(const Duration(minutes: 20));
        time.flushMicrotasks();
        expect(result, isNull);
        expect(failure, isA<TimeoutException>());
        expect(githubCanceled, isTrue);
        expect(requests.map((request) => request.url), [
          descriptor.mirrorUrl,
          descriptor.githubUrl,
        ]);
        expect(operations.files, isEmpty);
      });
    });

    test('already completed cancellation rejects before any request or partial file', () async {
      final operations = _FakeFileOperations();
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        return http.StreamedResponse(
          Stream.value(_payload),
          200,
          contentLength: _payload.length,
        );
      });
      final resolver = _resolver(client, fileOperations: operations);
      final cancel = Completer<void>()..complete();

      await expectLater(
        resolver.downloadApkToFile(
          _apkDescriptor(),
          destinationPath: '/cache/update.apk',
          abortTrigger: cancel.future,
        ),
        throwsA(isA<MirrorApkTransferCancelledException>()),
      );
      expect(requests, isEmpty);
      expect(operations.calls, isEmpty);
    });

    test('caller cancellation during a stalled body is prompt and never falls back', () {
      fakeAsync((time) {
        final descriptor = _apkDescriptor();
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final body = StreamController<List<int>>();
        final listened = Completer<void>();
        body.onListen = () => listened.complete();
        var canceled = false;
        body.onCancel = () {
          canceled = true;
          return Completer<void>().future;
        };
        final cancel = Completer<void>();
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          if (request.url == descriptor.mirrorUrl) {
            return http.StreamedResponse(
              body.stream,
              200,
              contentLength: descriptor.size,
            );
          }
          throw StateError('unexpected fallback ${request.url}');
        });
        final resolver = _resolver(client, fileOperations: operations);
        MirrorApkTransferResult? result;
        Object? failure;
        resolver
            .downloadApkToFile(
              descriptor,
              destinationPath: destination,
              abortTrigger: cancel.future,
            )
            .then<void>(
              (value) {
                result = value;
              },
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        expect(listened.isCompleted, isTrue);
        cancel.complete();
        time.flushMicrotasks();
        expect(failure, isNull);
        time.elapse(const Duration(milliseconds: 200));
        time.flushMicrotasks();
        expect(result, isNull);
        expect(failure, isA<MirrorApkTransferCancelledException>());
        expect(canceled, isTrue);
        expect(requests.map((request) => request.url), [descriptor.mirrorUrl]);
        expect(operations.files, isEmpty);
        time.elapse(const Duration(minutes: 5));
        expect(requests, hasLength(1));
        unawaited(body.close());
      });
    });

    test(
      'disposing the resolver cancels active transfers and rejects new ones',
      () {
        fakeAsync((time) {
          final descriptor = _apkDescriptor();
          final operations = _FakeFileOperations();
          final destination = '/cache/update.apk';
          final body = StreamController<List<int>>();
          final listened = Completer<void>();
          body.onListen = () => listened.complete();
          var canceled = false;
          body.onCancel = () {
            canceled = true;
            return Completer<void>().future;
          };
          final requests = <http.BaseRequest>[];
          final client = MockClient.streaming((request, _) async {
            requests.add(request);
            if (request.url == descriptor.mirrorUrl) {
              return http.StreamedResponse(
                body.stream,
                200,
                contentLength: descriptor.size,
              );
            }
            throw StateError('unexpected fallback ${request.url}');
          });
          final resolver = _resolver(client, fileOperations: operations);
          Object? failure;
          resolver
              .downloadApkToFile(descriptor, destinationPath: destination)
              .then<void>(
                (_) {},
                onError: (Object error) {
                  failure = error;
                },
              );
          time.flushMicrotasks();
          expect(listened.isCompleted, isTrue);
          resolver.dispose();
          time.flushMicrotasks();
          time.elapse(const Duration(milliseconds: 200));
          time.flushMicrotasks();
          expect(failure, isA<MirrorApkTransferCancelledException>());
          expect(canceled, isTrue);
          expect(requests.map((request) => request.url), [
            descriptor.mirrorUrl,
          ]);
          expect(operations.files, isEmpty);
          Object? rejected;
          resolver
              .downloadApkToFile(descriptor, destinationPath: destination)
              .then<void>(
                (_) {},
                onError: (Object error) {
                  rejected = error;
                },
              );
          time.flushMicrotasks();
          expect(rejected, isA<MirrorApkTransferCancelledException>());
          expect(requests, hasLength(1));
          expect(operations.opened, hasLength(1));
          unawaited(body.close());
        });
      },
    );

    test('cancellation while headers are pending is prompt and cancels late response', () {
      fakeAsync((time) {
        final descriptor = _apkDescriptor();
        final operations = _FakeFileOperations();
        final destination = '/cache/update.apk';
        final pending = Completer<http.StreamedResponse>();
        final lateBody = StreamController<List<int>>();
        var lateCanceled = false;
        lateBody.onCancel = () => lateCanceled = true;
        final cancel = Completer<void>();
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) {
          requests.add(request);
          return pending.future;
        });
        final resolver = _resolver(client, fileOperations: operations);
        Object? failure;
        resolver
            .downloadApkToFile(
              descriptor,
              destinationPath: destination,
              abortTrigger: cancel.future,
            )
            .then<void>(
              (_) {},
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        expect(requests, hasLength(1));
        cancel.complete();
        time.flushMicrotasks();
        expect(failure, isA<MirrorApkTransferCancelledException>());
        expect(operations.files, isEmpty);
        expect(requests, hasLength(1));
        pending.complete(
          http.StreamedResponse(
            lateBody.stream,
            200,
            contentLength: descriptor.size,
          ),
        );
        time.flushMicrotasks();
        expect(lateCanceled, isTrue);
        expect(requests, hasLength(1));
        expect(operations.files, isEmpty);
        unawaited(lateBody.close());
      });
    });

    test('synthetic GitHub credentials authenticate the control and never reach mirror or artifact requests', () async {
      const token = 'ghp-synthetic-android-pat';
      final operations = _FakeFileOperations();
      final payload = _payload;
      final metadata = _androidMetadataFor(payload);
      final descriptor = _apkDescriptor(bytes: payload);
      final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/download?sig=synthetic',
      );
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.host == 'api.github.com') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('[]')),
            200,
            contentLength: 2,
          );
        }
        if (request.url.path.endsWith('/channels.json')) {
          final bytes = utf8.encode(metadata);
          return http.StreamedResponse(
            Stream.value(bytes),
            200,
            contentLength: bytes.length,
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
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': cdn.toString()},
          );
        }
        if (request.url == cdn) {
          return http.StreamedResponse(
            Stream.value(payload),
            200,
            contentLength: payload.length,
          );
        }
        throw StateError('unexpected destination ${request.url}');
      });
      final store = _SyntheticCredentialStore();
      await store.write(key: GithubCredentialProvider.storageKey, value: token);
      final credentials = GithubCredentialProvider(store: store);
      await credentials.load();
      await githubGet(
        'https://api.github.com/repos/$_repo/releases',
        rateLimit: GithubRateLimit(now: () => _now),
        client: client,
        credentials: credentials,
      );
      expect(requests, hasLength(1));
      expect(requests.single.headers['authorization'], 'Bearer $token');

      final resolver = _resolver(client, fileOperations: operations);
      final resolved = await resolver.resolve(
        repository: _repo,
        sourceKind: _sourceKind,
        platform: _platform,
        channel: 'beta',
        asset: _assetFor(_tag),
      );
      expect(resolved, isNotNull);
      final result = await resolver.downloadApkToFile(
        resolved!,
        destinationPath: '/cache/update.apk',
      );
      expect(result.fromMirror, isTrue);
      expect(result.sha256, _sha256Of(payload));
      expect(requests.skip(1).map((request) => request.url), [
        Uri.parse('$mirrorReleaseOrigin/$_repo/channels.json'),
        descriptor.mirrorUrl,
        descriptor.githubUrl,
        cdn,
      ]);
      for (final request in requests.skip(1)) {
        expect(request.headers['authorization'], isNull);
        expect(request.headers['cookie'], isNull);
        expect(request.headers['proxy-authorization'], isNull);
        expect(request.headers['user-agent'], 'Decaid/${BuildInfo.version}');
        expect(request.url.toString(), isNot(contains(token)));
        for (final value in request.headers.values) {
          expect(value, isNot(contains(token)));
        }
      }
      expect(operations.files.keys, ['/cache/update.apk']);
      expect(operations.files['/cache/update.apk'], payload);
    });

    test(
      'file operations rename is synchronous and same-directory only',
      () async {
        final directory = Directory.systemTemp.createTempSync(
          'mirror_apk_rename',
        );
        final other = Directory.systemTemp.createTempSync(
          'mirror_apk_rename_other',
        );
        addTearDown(() {
          if (directory.existsSync()) directory.deleteSync(recursive: true);
          if (other.existsSync()) other.deleteSync(recursive: true);
        });
        final from = '${directory.path}/artifact.part';
        File(from).writeAsBytesSync([1, 2, 3]);
        final operations = const IoMirrorArtifactFileOperations();

        expect(
          () => operations.rename(from, '${other.path}/artifact.apk'),
          throwsA(isA<FileSystemException>()),
        );
        expect(File(from).existsSync(), isTrue);
        expect(File('${other.path}/artifact.apk').existsSync(), isFalse);

        operations.rename(from, '${directory.path}/artifact.apk');
        expect(File(from).existsSync(), isFalse);
        expect(File('${directory.path}/artifact.apk').readAsBytesSync(), [
          1,
          2,
          3,
        ]);
      },
    );
  });
}
