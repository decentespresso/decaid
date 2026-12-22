import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/services/mirror_apk_transfer.dart';
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';
import 'package:uuid/uuid.dart';

export 'package:reaprime/src/services/mirror_apk_transfer.dart'
    show
        MirrorApkTransferCancelledException,
        MirrorApkTransferResult,
        MirrorArtifactFileOperations,
        MirrorArtifactSink,
        IoMirrorArtifactFileOperations,
        IoMirrorArtifactSink,
        mirrorApkIdleTimeout,
        mirrorApkTotalTimeout;

const mirrorReleaseOrigin = 'https://fast.decentespresso.com:443';
const mirrorMetadataMaxBytes = 512 * 1024;
const mirrorArtifactMaxBytes = 64 * 1024 * 1024;
const mirrorApkArtifactMaxBytes = 256 * 1024 * 1024;
const mirrorRedirectLimit = 5;
const mirrorFreshnessWindow = Duration(hours: 2);
const mirrorFutureSkew = Duration(minutes: 5);
const _redirectStatuses = {301, 302, 303, 307, 308};

final class MirrorReleasePolicy {
  const MirrorReleasePolicy({
    required this.repository,
    required this.sourceKind,
    required this.platform,
    required this.assetTemplate,
    required this.enabled,
    this.maxArtifactBytes = mirrorArtifactMaxBytes,
    this.streamOnly = false,
  });

  final String repository;
  final String sourceKind;
  final String platform;
  final String assetTemplate;
  final bool enabled;
  final int maxArtifactBytes;
  final bool streamOnly;

  String assetFor(String tag) => assetTemplate.replaceAll('{tag}', tag);

  bool matches({
    required String repository,
    required String sourceKind,
    required String platform,
  }) =>
      this.repository == repository &&
      this.sourceKind == sourceKind &&
      this.platform == platform;
}

const mirrorReleasePolicies = <MirrorReleasePolicy>[
  MirrorReleasePolicy(
    repository: 'decentespresso/streamline-js',
    sourceKind: 'github_release',
    platform: '',
    assetTemplate: 'streamline.js-{tag}.zip',
    enabled: true,
  ),
  MirrorReleasePolicy(
    repository: 'decentespresso/decaid',
    sourceKind: 'app release',
    platform: 'android',
    assetTemplate: 'decaid-android-{tag}.apk',
    enabled: false,
    maxArtifactBytes: mirrorApkArtifactMaxBytes,
    streamOnly: true,
  ),
  MirrorReleasePolicy(
    repository: 'decentespresso/decaid',
    sourceKind: 'app release',
    platform: 'windows-x64',
    assetTemplate: 'decaid-windows-x64-{tag}.zip',
    enabled: false,
  ),
  MirrorReleasePolicy(
    repository: 'decentespresso/decaid',
    sourceKind: 'app release',
    platform: 'macos',
    assetTemplate: 'decaid-macos-{tag}.zip',
    enabled: false,
  ),
];

final class MirrorReleaseDescriptor {
  const MirrorReleaseDescriptor({
    required this.repository,
    required this.sourceKind,
    required this.platform,
    required this.channel,
    required this.tag,
    required this.asset,
    required this.mirrorUrl,
    required this.githubUrl,
    required this.pointerUrl,
    required this.sha256,
    required this.size,
    required this.publishedAt,
    required this.prerelease,
    required this.body,
    required this.reconciledAt,
    this.requestedAsset,
    this.includePrerelease = false,
  });

  final String repository;
  final String sourceKind;
  final String platform;
  final String channel;
  final String tag;
  final String asset;
  final Uri mirrorUrl;
  final Uri githubUrl;
  final Uri pointerUrl;
  final String sha256;
  final int size;
  final DateTime publishedAt;
  final bool prerelease;
  final String body;
  final DateTime reconciledAt;
  final String? requestedAsset;
  final bool includePrerelease;
}

final class MirrorArtifactResult {
  const MirrorArtifactResult({required this.bytes, required this.fromMirror});

  final List<int> bytes;
  final bool fromMirror;
}

final class MirrorArtifactIntegrityException implements UserFacingException {
  const MirrorArtifactIntegrityException(this.detail);

  final String detail;

  @override
  String get message =>
      'Release integrity verification failed. The downloaded '
      'package was discarded; existing files are unchanged. Check the source and try again.';

  @override
  String toString() => 'MirrorArtifactIntegrityException: $detail';
}

final class MirrorArtifactSecurityException implements Exception {
  const MirrorArtifactSecurityException(this.message);

  final String message;

  @override
  String toString() => 'MirrorArtifactSecurityException: $message';
}

final class MirrorReleaseResolver {
  MirrorReleaseResolver({
    http.Client? client,
    DateTime Function()? now,
    this.version = BuildInfo.version,
    Set<String> disabledRepositories = const {},
    Set<String> disabledPlatforms = const {},
    this.logger,
    @visibleForTesting bool enableAndroidFixturePolicy = false,
    @visibleForTesting MirrorArtifactFileOperations? artifactFileOperations,
  }) : _injectedClient = client,
       _now = now ?? clock.now,
       _disabledRepositories = Set.unmodifiable(disabledRepositories),
       _disabledPlatforms = Set.unmodifiable(disabledPlatforms),
       // ignore: prefer_initializing_formals — named parameters cannot be private.
       _enableAndroidFixturePolicy = enableAndroidFixturePolicy,
       _artifactFileOperations =
           artifactFileOperations ?? const IoMirrorArtifactFileOperations();

  final http.Client? _injectedClient;
  final DateTime Function() _now;
  final String version;
  final Set<String> _disabledRepositories;
  final Set<String> _disabledPlatforms;
  final void Function(String message)? logger;
  final bool _enableAndroidFixturePolicy;
  final MirrorArtifactFileOperations _artifactFileOperations;
  final Set<Completer<void>> _activeTransfers = {};
  bool _disposed = false;

  Future<MirrorReleaseDescriptor?> resolve({
    required String repository,
    required String sourceKind,
    required String platform,
    required String channel,
    String? asset,
    void Function()? onDiscoveryAttempt,
  }) async {
    if (_disposed) {
      _log('mirror discovery: disposed');
      return null;
    }
    return _withClient((client) async {
      final policy = _policyFor(repository, sourceKind, platform);
      if (policy == null ||
          !_policyEnabled(policy) ||
          _disabledRepositories.contains(repository) ||
          _disabledPlatforms.contains(platform) ||
          (channel != 'stable' && channel != 'beta')) {
        _log('mirror discovery: not eligible');
        return null;
      }
      if (asset != null && !_assetMatchesTemplateShape(asset, policy)) {
        _log('mirror discovery: not eligible');
        return null;
      }
      if (_disposed) {
        _log('mirror discovery: disposed');
        return null;
      }

      onDiscoveryAttempt?.call();
      final metadataUrl = _metadataUrl(repository);
      final abort = Completer<void>();
      _activeTransfers.add(abort);
      try {
        final response = await releaseStreamRequest(
          client,
          metadataUrl,
          headers: {'Cache-Control': 'no-cache'},
          maxRedirects: 0,
          version: version,
          redirectValidator: (_, _) => false,
          requestTimeout: const Duration(seconds: 15),
          totalTimeout: const Duration(seconds: 15),
          maxResponseHeaderBytes: 16 * 1024,
          maxResponseBodyBytes: mirrorMetadataMaxBytes,
          cancelResponseBodyOnRejection: true,
          abortTrigger: abort.future,
        );
        if (_disposed) {
          await _cancelResponseStream(response.stream);
          _log('mirror discovery: disposed');
          return null;
        }
        if (response.statusCode != 200) {
          await _cancelResponseStream(response.stream);
          _log('mirror discovery: metadata unavailable');
          return null;
        }
        final bytes = await _readBounded(
          response.stream,
          mirrorMetadataMaxBytes,
          totalTimeout: const Duration(seconds: 15),
        );
        if (_disposed) {
          _log('mirror discovery: disposed');
          return null;
        }
        final data = jsonDecode(utf8.decode(bytes));
        return _parseDescriptor(
          data,
          policy: policy,
          repository: repository,
          sourceKind: sourceKind,
          platform: platform,
          channel: channel,
          requestedAsset: asset,
        );
      } catch (error) {
        if (error is MirrorReleaseValidationException) {
          _log('mirror discovery: metadata rejected');
        } else {
          _log('mirror discovery: transport failure ${error.runtimeType}');
        }
        return null;
      } finally {
        _activeTransfers.remove(abort);
      }
    });
  }

  Future<MirrorArtifactResult> downloadWithSource(
    MirrorReleaseDescriptor descriptor,
  ) async {
    _validateDescriptorForTransfer(descriptor);
    return _withClient((client) async {
      try {
        final bytes = await _download(
          client,
          descriptor.mirrorUrl,
          descriptor,
          allowMirrorRedirect: true,
        );
        _log('mirror artifact: mirror');
        return MirrorArtifactResult(bytes: bytes, fromMirror: true);
      } on MirrorArtifactIntegrityException {
        _log('mirror artifact: integrity rejection');
        rethrow;
      } on MirrorArtifactSecurityException {
        _log('mirror artifact: destination rejection');
        rethrow;
      } on ReleaseRedirectRejectedException {
        _log('mirror artifact: destination rejection');
        throw const MirrorArtifactSecurityException(
          'artifact redirect destination is not allowed',
        );
      } on ReleaseResponseSizeException {
        _log('mirror artifact: integrity rejection');
        throw const MirrorArtifactIntegrityException('artifact is too large');
      } catch (_) {
        _log('mirror artifact: exact GitHub fallback');
        final bytes = await _download(
          client,
          descriptor.githubUrl,
          descriptor,
          allowMirrorRedirect: false,
        );
        return MirrorArtifactResult(bytes: bytes, fromMirror: false);
      }
    });
  }

  Future<List<int>> download(MirrorReleaseDescriptor descriptor) async =>
      (await downloadWithSource(descriptor)).bytes;

  Future<MirrorApkTransferResult> downloadApkToFile(
    MirrorReleaseDescriptor descriptor, {
    required String destinationPath,
    void Function(double progress)? onProgress,
    Future<void>? abortTrigger,
  }) async {
    _validateDescriptorForTransfer(descriptor, streamed: true);
    if (_disposed) throw const MirrorApkTransferCancelledException();
    final abort = Completer<void>();
    _activeTransfers.add(abort);
    var finished = false;
    if (abortTrigger != null) {
      void onAbort() {
        if (!finished) _completeAbort(abort);
      }

      abortTrigger.then<void>(
        (_) => onAbort(),
        onError: (Object _) => onAbort(),
      );
      await Future<void>.value();
      if (abort.isCompleted) {
        _activeTransfers.remove(abort);
        throw const MirrorApkTransferCancelledException();
      }
    }
    try {
      if (abort.isCompleted) throw const MirrorApkTransferCancelledException();
      final mirrorGuard = _ApkAttemptGuard(abort);
      try {
        await mirrorGuard.waitLocal(
          () => _validateApkDestination(destinationPath),
          timeoutMessage: 'release artifact destination timeout',
        );
        mirrorGuard.throwIfCancelled();
        mirrorGuard.throwIfExpired();
        return await _withClient((client) async {
          try {
            return await _downloadApkAttempt(
              client,
              descriptor,
              destinationPath: destinationPath,
              url: descriptor.mirrorUrl,
              allowMirrorRedirect: true,
              fromMirror: true,
              onProgress: onProgress,
              abort: abort,
              guard: mirrorGuard,
            );
          } on _MirrorTransportFailure {
            if (abort.isCompleted) {
              throw const MirrorApkTransferCancelledException();
            }
            _log('mirror artifact: exact GitHub fallback');
            mirrorGuard.dispose();
            final fallbackGuard = _ApkAttemptGuard(abort);
            try {
              return await _downloadApkAttempt(
                client,
                descriptor,
                destinationPath: destinationPath,
                url: descriptor.githubUrl,
                allowMirrorRedirect: false,
                fromMirror: false,
                onProgress: onProgress,
                abort: abort,
                guard: fallbackGuard,
              );
            } on _MirrorTransportFailure catch (fallbackFailure) {
              if (abort.isCompleted) {
                throw const MirrorApkTransferCancelledException();
              }
              Error.throwWithStackTrace(
                fallbackFailure.error,
                fallbackFailure.stackTrace ?? StackTrace.current,
              );
            } finally {
              fallbackGuard.dispose();
            }
          }
        });
      } finally {
        mirrorGuard.dispose();
      }
    } finally {
      finished = true;
      _activeTransfers.remove(abort);
    }
  }

  Future<MirrorApkTransferResult> _downloadApkAttempt(
    http.Client client,
    MirrorReleaseDescriptor descriptor, {
    required String destinationPath,
    required Uri url,
    required bool allowMirrorRedirect,
    required bool fromMirror,
    required void Function(double progress)? onProgress,
    required Completer<void> abort,
    required _ApkAttemptGuard guard,
  }) async {
    guard.throwIfCancelled();
    final partialPath = '$destinationPath.${const Uuid().v4()}.part';
    _OwnedApkSink? owner;
    var openAbandoned = false;
    var lateDiscarded = false;
    MirrorArtifactSink? completedOpen;
    Future<void> discardLate(MirrorArtifactSink lateSink) async {
      if (lateDiscarded) return;
      lateDiscarded = true;
      try {
        await lateSink.close().timeout(releaseCleanupBound);
      } catch (_) {}
      await _deletePartial(partialPath);
    }

    try {
      final openFuture = _artifactFileOperations.openPartial(partialPath);
      final trackedOpen = openFuture.then<MirrorArtifactSink>(
        (value) {
          if (openAbandoned) {
            unawaited(discardLate(value));
            throw const MirrorApkTransferCancelledException();
          }
          completedOpen = value;
          return value;
        },
        onError: (Object error, StackTrace stackTrace) {
          if (openAbandoned) {
            throw const MirrorApkTransferCancelledException();
          }
          Error.throwWithStackTrace(error, stackTrace);
        },
      );
      unawaited(trackedOpen.then<void>((_) {}, onError: (Object _) {}));
      late MirrorArtifactSink openedSink;
      try {
        openedSink = await guard.waitLocal(
          () => trackedOpen,
          timeoutMessage: 'release artifact open timeout',
        );
      } catch (_) {
        openAbandoned = true;
        final late = completedOpen;
        if (late != null) unawaited(discardLate(late));
        rethrow;
      }
      final owned = _OwnedApkSink(openedSink);
      owner = owned;
      guard.throwIfCancelled();
      guard.throwIfExpiredTransport();
      final http.StreamedResponse response;
      try {
        response = await releaseStreamRequest(
          client,
          url,
          maxRedirects: mirrorRedirectLimit,
          version: version,
          abortTrigger: abort.future,
          requestTimeout: mirrorApkIdleTimeout,
          totalTimeoutTrigger: guard.expiry,
          strictRedirectRejection: true,
          maxResponseHeaderBytes: 16 * 1024,
          maxResponseBodyBytes: descriptor.size,
          cancelResponseBodyOnRejection: true,
          rawRedirectValidator: _isSafeRawPath,
          redirectValidator: (current, next) => _allowArtifactRedirect(
            current,
            next,
            descriptor,
            allowMirrorRedirect: allowMirrorRedirect,
          ),
        );
      } on ReleaseRequestCancelledException {
        throw const MirrorApkTransferCancelledException();
      } on ReleaseRedirectRejectedException {
        throw const MirrorArtifactSecurityException(
          'artifact redirect destination is not allowed',
        );
      } on ReleaseResponseHeaderSizeException catch (error, stackTrace) {
        if (guard.isCancelled) {
          throw const MirrorApkTransferCancelledException();
        }
        if (error.statusCode != null &&
            _redirectStatuses.contains(error.statusCode)) {
          throw const MirrorArtifactSecurityException(
            'artifact redirect destination is not allowed',
          );
        }
        throw _MirrorTransportFailure(error, stackTrace);
      } on ReleaseResponseSizeException catch (error) {
        if (error.statusCode != null &&
            _redirectStatuses.contains(error.statusCode)) {
          throw const MirrorArtifactSecurityException(
            'artifact redirect limit exceeded',
          );
        }
        if (error.statusCode != null && error.statusCode != 200) {
          throw _MirrorTransportFailure(
            http.ClientException(
              'Release artifact returned HTTP ${error.statusCode}',
              url,
            ),
          );
        }
        throw const MirrorArtifactIntegrityException('artifact is too large');
      } catch (error, stackTrace) {
        if (guard.isCancelled) {
          throw const MirrorApkTransferCancelledException();
        }
        throw _MirrorTransportFailure(error, stackTrace);
      }
      if (guard.isCancelled) {
        await cancelBoundedStream(response.stream);
        throw const MirrorApkTransferCancelledException();
      }
      if (guard.isExpired) {
        await cancelBoundedStream(response.stream);
        throw _MirrorTransportFailure(
          TimeoutException('release response total timeout'),
        );
      }
      if (_redirectStatuses.contains(response.statusCode)) {
        await cancelBoundedStream(response.stream);
        throw const MirrorArtifactSecurityException(
          'artifact redirect destination is not allowed',
        );
      }
      if (response.statusCode != 200) {
        await cancelBoundedStream(response.stream);
        throw _MirrorTransportFailure(
          http.ClientException(
            'Release artifact returned HTTP ${response.statusCode}',
            url,
          ),
        );
      }
      final contentLength = response.contentLength;
      if (contentLength != null &&
          contentLength >= 0 &&
          contentLength > descriptor.size) {
        await cancelBoundedStream(response.stream);
        throw const MirrorArtifactIntegrityException('artifact is too large');
      }
      await _streamApkToSink(
        response: response,
        descriptor: descriptor,
        sink: owned,
        onProgress: onProgress,
        guard: guard,
      );
      guard.throwIfCancelled();
      await guard.waitLocal(
        owned.flush,
        timeoutMessage: 'release artifact flush timeout',
      );
      guard.throwIfCancelled();
      await guard.waitLocal(
        owned.close,
        timeoutMessage: 'release artifact close timeout',
      );
      guard.throwIfCancelled();
      if (guard.isExpired) {
        throw TimeoutException('release artifact publish timeout');
      }
      if (!owned.closed) {
        throw StateError('artifact sink is not closed');
      }
      _artifactFileOperations.rename(partialPath, destinationPath);
      return MirrorApkTransferResult(
        path: destinationPath,
        bytes: descriptor.size,
        sha256: descriptor.sha256,
        fromMirror: fromMirror,
      );
    } catch (error, stackTrace) {
      final Object? cleanupError;
      if (owner != null) {
        cleanupError = await owner.abandonAndCleanup(
          delete: () => _artifactFileOperations.deleteIfExists(partialPath),
        );
      } else {
        cleanupError = await _deletePartial(partialPath);
      }
      if (error is _MirrorTransportFailure && cleanupError != null) {
        Error.throwWithStackTrace(cleanupError, stackTrace);
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<Object?> _deletePartial(String path) async {
    try {
      await _artifactFileOperations
          .deleteIfExists(path)
          .timeout(releaseCleanupBound);
      return null;
    } catch (error) {
      return error;
    }
  }

  Future<void> _streamApkToSink({
    required http.StreamedResponse response,
    required MirrorReleaseDescriptor descriptor,
    required MirrorArtifactSink sink,
    required void Function(double progress)? onProgress,
    required _ApkAttemptGuard guard,
  }) async {
    final iterator = StreamIterator<List<int>>(response.stream);
    final digestOutput = _DigestSink();
    var digestClosed = false;
    final digestInput = sha256.startChunkedConversion(digestOutput);
    var received = 0;
    var idle = Completer<void>();
    Timer? idleTimer;
    void resetIdle() {
      idleTimer?.cancel();
      idle = Completer<void>();
      final current = idle;
      idleTimer = Timer(mirrorApkIdleTimeout, () {
        if (!current.isCompleted) current.complete();
      });
    }

    resetIdle();
    try {
      while (true) {
        guard.throwIfCancelled();
        guard.throwIfExpiredTransport();
        final hasNext = await _awaitApkChunk(
          iterator,
          guard,
          idle: idle.future,
          timeoutMessage: 'release response idle timeout',
        );
        if (!hasNext) break;
        final chunk = iterator.current;
        if (chunk.isEmpty) continue;
        if (received + chunk.length > descriptor.size) {
          throw const MirrorArtifactIntegrityException('artifact is too large');
        }
        await guard.waitLocal(
          () => sink.write(chunk),
          timeoutMessage: 'release artifact write timeout',
        );
        guard.throwIfCancelled();
        digestInput.add(chunk);
        received += chunk.length;
        resetIdle();
        onProgress?.call(received / descriptor.size);
        guard.throwIfCancelled();
      }
      if (received != descriptor.size) {
        throw MirrorArtifactIntegrityException(
          'artifact size mismatch: expected ${descriptor.size}, got $received',
        );
      }
      digestInput.close();
      digestClosed = true;
      final digest = digestOutput.value?.toString();
      if (digest != descriptor.sha256) {
        throw const MirrorArtifactIntegrityException(
          'artifact SHA-256 mismatch',
        );
      }
    } finally {
      idleTimer?.cancel();
      if (!digestClosed) {
        try {
          digestInput.close();
        } catch (_) {}
      }
      try {
        await iterator.cancel().timeout(releaseCleanupBound);
      } catch (_) {}
    }
  }

  Future<bool> _awaitApkChunk(
    StreamIterator<List<int>> iterator,
    _ApkAttemptGuard guard, {
    required Future<void> idle,
    required String timeoutMessage,
  }) async {
    try {
      return await guard.wait(
        iterator.moveNext,
        timeoutTrigger: idle,
        timeoutMessage: timeoutMessage,
        localTimeout: false,
      );
    } on MirrorApkTransferCancelledException {
      rethrow;
    } on _MirrorTransportFailure {
      rethrow;
    } on ReleaseResponseSizeException {
      throw const MirrorArtifactIntegrityException('artifact is too large');
    } catch (error, stackTrace) {
      throw _MirrorTransportFailure(error, stackTrace);
    }
  }

  Future<void> _validateApkDestination(String destinationPath) async {
    if (destinationPath.isEmpty ||
        destinationPath.contains('\u0000') ||
        destinationPath.endsWith('/')) {
      throw const MirrorArtifactSecurityException(
        'artifact destination is not allowed',
      );
    }
    final type = await _artifactFileOperations.type(destinationPath);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw const MirrorArtifactSecurityException(
        'artifact destination is not allowed',
      );
    }
  }

  Future<T> _withClient<T>(
    Future<T> Function(http.Client client) action,
  ) async {
    final injected = _injectedClient;
    if (injected != null) return action(injected);
    final owned = http.Client();
    try {
      return await action(owned);
    } finally {
      owned.close();
    }
  }

  void close() {
    if (_disposed) return;
    _disposed = true;
    for (final abort in _activeTransfers.toList(growable: false)) {
      _completeAbort(abort);
    }
  }

  void dispose() => close();

  void _completeAbort(Completer<void> abort) {
    if (!abort.isCompleted) abort.complete();
  }

  bool _policyEnabled(MirrorReleasePolicy policy) =>
      policy.enabled ||
      (_enableAndroidFixturePolicy &&
          policy.repository == 'decentespresso/decaid' &&
          policy.sourceKind == 'app release' &&
          policy.platform == 'android');

  void _validateDescriptorForTransfer(
    MirrorReleaseDescriptor descriptor, {
    bool streamed = false,
  }) {
    final policy = _policyFor(
      descriptor.repository,
      descriptor.sourceKind,
      descriptor.platform,
    );
    if (policy == null ||
        !_policyEnabled(policy) ||
        policy.streamOnly != streamed ||
        _disabledRepositories.contains(descriptor.repository) ||
        _disabledPlatforms.contains(descriptor.platform) ||
        (descriptor.channel != 'stable' && descriptor.channel != 'beta') ||
        !_fullSemverTag.hasMatch(descriptor.tag) ||
        (descriptor.channel == 'stable' && descriptor.prerelease) ||
        descriptor.asset != policy.assetFor(descriptor.tag) ||
        descriptor.prerelease != _isPrereleaseTag(descriptor.tag) ||
        !_isExactUri(
          descriptor.mirrorUrl,
          _mirrorArtifactUrl(
            descriptor.repository,
            descriptor.tag,
            descriptor.asset,
          ),
        ) ||
        !_isExactUri(
          descriptor.githubUrl,
          _githubArtifactUrl(
            descriptor.repository,
            descriptor.tag,
            descriptor.asset,
          ),
        ) ||
        !_isExactUri(
          descriptor.pointerUrl,
          _pointerUrl(
            descriptor.repository,
            descriptor.platform,
            descriptor.channel,
          ),
        ) ||
        !_sha256Pattern.hasMatch(descriptor.sha256) ||
        descriptor.size <= 0 ||
        descriptor.size > policy.maxArtifactBytes) {
      throw const MirrorArtifactSecurityException(
        'artifact descriptor is not an allowed immutable release',
      );
    }
  }

  MirrorReleasePolicy? _policyFor(
    String repository,
    String sourceKind,
    String platform,
  ) {
    for (final policy in mirrorReleasePolicies) {
      if (policy.matches(
        repository: repository,
        sourceKind: sourceKind,
        platform: platform,
      )) {
        return policy;
      }
    }
    return null;
  }

  MirrorReleaseDescriptor? _parseDescriptor(
    dynamic raw, {
    required MirrorReleasePolicy policy,
    required String repository,
    required String sourceKind,
    required String platform,
    required String channel,
    required String? requestedAsset,
  }) {
    if (raw is! Map<String, dynamic> ||
        raw['repo'] != repository ||
        raw['sync_status'] != 'ok') {
      throw const MirrorReleaseValidationException();
    }
    final reconciledAt = _parseUtcTimestamp(raw['last_successful_sync_at']);
    final age = _now().toUtc().difference(reconciledAt);
    if (age > mirrorFreshnessWindow || age < -mirrorFutureSkew) {
      throw const MirrorReleaseValidationException();
    }
    final channels = raw['channels'];
    if (channels is! List) throw const MirrorReleaseValidationException();
    final matching = channels
        .where((entry) {
          if (entry is! Map<String, dynamic>) return false;
          return entry['channel'] == channel && entry['platform'] == platform;
        })
        .toList(growable: false);
    if (matching.length != 1) {
      throw const MirrorReleaseValidationException();
    }
    final entry = matching.single;
    if (entry['status'] != 'ok' || entry['channel'] != channel) {
      throw const MirrorReleaseValidationException();
    }

    final tag = _requiredString(entry['tag']);
    if (!_fullSemverTag.hasMatch(tag) ||
        (channel == 'stable' && entry['prerelease'] == true)) {
      throw const MirrorReleaseValidationException();
    }
    final expectedAsset = policy.assetFor(tag);
    final asset = _requiredString(entry['asset']);
    if (asset != expectedAsset ||
        (requestedAsset != null && requestedAsset != expectedAsset)) {
      throw const MirrorReleaseValidationException();
    }
    final pointerUrl = _requiredUri(entry['pointer']);
    final expectedPointer = _pointerUrl(repository, platform, channel);
    final mirrorUrl = _requiredUri(entry['url']);
    final expectedMirror = _mirrorArtifactUrl(repository, tag, asset);
    if (!_isExactUri(pointerUrl, expectedPointer) ||
        !_isExactUri(mirrorUrl, expectedMirror)) {
      throw const MirrorReleaseValidationException();
    }
    final sha = _requiredString(entry['sha256']);
    if (!_sha256Pattern.hasMatch(sha)) {
      throw const MirrorReleaseValidationException();
    }
    final size = entry['size'];
    if (size is! int || size <= 0 || size > policy.maxArtifactBytes) {
      throw const MirrorReleaseValidationException();
    }
    final publishedAt = _parseUtcTimestamp(entry['published_at']);
    final prerelease = entry['prerelease'];
    final body = entry['body'];
    if (prerelease is! bool ||
        body is! String ||
        prerelease != _isPrereleaseTag(tag)) {
      throw const MirrorReleaseValidationException();
    }
    final githubUrl = _githubArtifactUrl(repository, tag, asset);
    return MirrorReleaseDescriptor(
      repository: repository,
      sourceKind: sourceKind,
      platform: platform,
      channel: channel,
      tag: tag,
      asset: asset,
      mirrorUrl: mirrorUrl,
      githubUrl: githubUrl,
      pointerUrl: pointerUrl,
      sha256: sha,
      size: size,
      publishedAt: publishedAt,
      prerelease: prerelease,
      body: body,
      reconciledAt: reconciledAt,
      requestedAsset: requestedAsset,
      includePrerelease: channel == 'beta',
    );
  }

  Future<List<int>> _download(
    http.Client client,
    Uri url,
    MirrorReleaseDescriptor descriptor, {
    required bool allowMirrorRedirect,
  }) async {
    late final http.StreamedResponse response;
    try {
      response = await releaseStreamRequest(
        client,
        url,
        maxRedirects: mirrorRedirectLimit,
        version: version,
        requestTimeout: const Duration(seconds: 30),
        totalTimeout: const Duration(seconds: 60),
        maxResponseHeaderBytes: 16 * 1024,
        maxResponseBodyBytes: descriptor.size,
        cancelResponseBodyOnRejection: true,
        rawRedirectValidator: _isSafeRawPath,
        redirectValidator: (current, next) => _allowArtifactRedirect(
          current,
          next,
          descriptor,
          allowMirrorRedirect: allowMirrorRedirect,
        ),
      );
    } on ReleaseResponseSizeException catch (error) {
      if (error.statusCode != null && error.statusCode != 200) {
        throw http.ClientException(
          'Release artifact returned HTTP ${error.statusCode}',
          url,
        );
      }
      throw const MirrorArtifactIntegrityException('artifact is too large');
    } on ReleaseRedirectRejectedException {
      throw const MirrorArtifactSecurityException(
        'artifact redirect destination is not allowed',
      );
    }
    if (response.statusCode != 200) {
      await _cancelResponseStream(response.stream);
      throw http.ClientException(
        'Release artifact returned HTTP ${response.statusCode}',
        url,
      );
    }
    final contentLength = response.contentLength;
    if (contentLength != null &&
        contentLength >= 0 &&
        contentLength > descriptor.size) {
      await response.stream.drain<void>();
      throw const MirrorArtifactIntegrityException('artifact is too large');
    }
    try {
      return await _readBounded(
        response.stream,
        descriptor.size,
        exactSize: descriptor.size,
        expectedSha256: descriptor.sha256,
      );
    } on ReleaseResponseSizeException {
      throw const MirrorArtifactIntegrityException('artifact is too large');
    }
  }

  bool _allowArtifactRedirect(
    Uri current,
    Uri next,
    MirrorReleaseDescriptor descriptor, {
    required bool allowMirrorRedirect,
  }) {
    if (!_isSafeRedirectUri(next)) return false;
    if (allowMirrorRedirect &&
        _isExactUri(current, descriptor.mirrorUrl) &&
        _isExactUri(next, descriptor.githubUrl)) {
      return true;
    }
    if (_isExactUri(current, descriptor.githubUrl) && _isGithubCdn(next)) {
      return true;
    }
    if (_isGithubCdn(current) && _isGithubCdn(next)) return true;
    return false;
  }

  void _log(String message) => logger?.call(message);
}

final class _MirrorTransportFailure implements Exception {
  const _MirrorTransportFailure(this.error, [this.stackTrace]);

  final Object error;
  final StackTrace? stackTrace;
}

final class _OwnedApkSink implements MirrorArtifactSink {
  _OwnedApkSink(this._sink);

  final MirrorArtifactSink _sink;
  Future<void>? _pendingOperation;
  Future<void>? _closeFuture;
  bool _closeStarted = false;
  bool _closed = false;

  bool get closed => _closed;

  @override
  Future<void> write(List<int> bytes) => _track(() => _sink.write(bytes));

  @override
  Future<void> flush() => _track(_sink.flush);

  @override
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    _closeStarted = true;
    final closing = _track(_sink.close).then<void>((_) {
      _closed = true;
    });
    _closeFuture = closing;
    unawaited(closing.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    return closing;
  }

  Future<T> _track<T>(Future<T> Function() operation) {
    final future = Future<T>.sync(operation);
    late final Future<void> tracked;
    tracked = future.then<void>(
      (_) {
        if (identical(_pendingOperation, tracked)) _pendingOperation = null;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_pendingOperation, tracked)) _pendingOperation = null;
      },
    );
    _pendingOperation = tracked;
    return future;
  }

  Future<Object?> abandonAndCleanup({
    required Future<void> Function() delete,
  }) async {
    final pending = _pendingOperation;
    Object? cleanupError;
    if (pending == null) {
      if (!_closed && !_closeStarted) {
        try {
          await close().timeout(releaseCleanupBound);
        } catch (error) {
          cleanupError = error;
        }
      }
      try {
        await delete().timeout(releaseCleanupBound);
      } catch (error) {
        cleanupError ??= error;
      }
      return cleanupError;
    }

    try {
      await delete().timeout(releaseCleanupBound);
    } catch (error) {
      cleanupError = error;
    }
    unawaited(
      pending.then<void>(
        (_) => _lateCleanup(delete),
        onError: (Object _, StackTrace _) => _lateCleanup(delete),
      ),
    );
    return cleanupError;
  }

  Future<void> _lateCleanup(Future<void> Function() delete) async {
    final closing = _closeFuture;
    if (closing != null) {
      try {
        await closing.timeout(releaseCleanupBound);
      } catch (_) {}
    } else if (!_closed) {
      try {
        await close().timeout(releaseCleanupBound);
      } catch (_) {}
    }
    try {
      await delete().timeout(releaseCleanupBound);
    } catch (_) {}
  }
}

final class _ApkAttemptGuard {
  _ApkAttemptGuard(this._abort) {
    if (_abort.isCompleted) {
      _cancelled = true;
    } else {
      _abort.future.then<void>(
        (_) => _markCancelled(),
        onError: (Object _) => _markCancelled(),
      );
    }
    _expiryTimer = Timer(mirrorApkTotalTimeout, _markExpired);
  }

  final Completer<void> _abort;
  final Completer<void> _expiry = Completer<void>();
  Timer? _expiryTimer;
  bool _cancelled = false;
  bool _expired = false;
  void Function()? _cancelWait;
  void Function()? _expireWait;

  bool get isCancelled => _cancelled || _abort.isCompleted;
  bool get isExpired => _expired;
  Future<void> get expiry => _expiry.future;

  void _markCancelled() {
    _cancelled = true;
    final prevent = _cancelWait;
    _cancelWait = null;
    _expireWait = null;
    prevent?.call();
  }

  void _markExpired() {
    _expired = true;
    if (!_expiry.isCompleted) _expiry.complete();
    final expire = _expireWait;
    _cancelWait = null;
    _expireWait = null;
    expire?.call();
  }

  void throwIfCancelled() {
    if (isCancelled) throw const MirrorApkTransferCancelledException();
  }

  void throwIfExpired() {
    if (_expired) throw TimeoutException('release response total timeout');
  }

  void throwIfExpiredTransport() {
    if (_expired) {
      throw _MirrorTransportFailure(
        TimeoutException('release response total timeout'),
      );
    }
  }

  void dispose() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _cancelWait = null;
    _expireWait = null;
  }

  Future<T> wait<T>(
    Future<T> Function() operation, {
    Future<void>? timeoutTrigger,
    required String timeoutMessage,
    required bool localTimeout,
  }) async {
    throwIfCancelled();
    if (_expired) _throwTimeout(timeoutMessage, localTimeout);
    final result = Completer<T>();
    void completeError(Object error, [StackTrace? stackTrace]) {
      if (!result.isCompleted) {
        result.completeError(error, stackTrace ?? StackTrace.current);
      }
    }

    void cancelNow() => completeError(
      const MirrorApkTransferCancelledException(),
      StackTrace.current,
    );
    void expireNow() => completeError(
      _timeoutError(timeoutMessage, localTimeout),
      StackTrace.current,
    );
    _cancelWait = cancelNow;
    _expireWait = expireNow;
    if (timeoutTrigger != null) {
      timeoutTrigger.then<void>(
        (_) {
          if (!result.isCompleted) expireNow();
        },
        onError: (Object _, StackTrace _) {
          if (!result.isCompleted) expireNow();
        },
      );
    }
    try {
      Future<T>.sync(operation).then<void>(
        (value) {
          if (!result.isCompleted) result.complete(value);
        },
        onError: (Object error, StackTrace stackTrace) {
          completeError(error, stackTrace);
        },
      );
      return await result.future;
    } finally {
      _cancelWait = null;
      _expireWait = null;
    }
  }

  Future<T> waitLocal<T>(
    Future<T> Function() operation, {
    required String timeoutMessage,
  }) => wait(operation, timeoutMessage: timeoutMessage, localTimeout: true);

  Object _timeoutError(String message, bool localTimeout) {
    final error = TimeoutException(message);
    return localTimeout ? error : _MirrorTransportFailure(error);
  }

  Never _throwTimeout(String message, bool localTimeout) {
    throw _timeoutError(message, localTimeout);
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

final _fullSemverTag = RegExp(
  r'^v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
  r'(?:-(?:0|[1-9]\d*|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*)'
  r'(?:\.(?:0|[1-9]\d*|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*))*)?'
  r'(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$',
);
final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

bool _isPrereleaseTag(String tag) {
  return tag.split('+').first.contains('-');
}

final class MirrorReleaseValidationException implements Exception {
  const MirrorReleaseValidationException();
}

Uri _metadataUrl(String repository) =>
    Uri.parse('$mirrorReleaseOrigin/$repository/channels.json');

Uri _pointerUrl(
  String repository,
  String platform,
  String channel,
) => Uri.parse(
  '$mirrorReleaseOrigin/$repository/${platform.isEmpty ? '' : '$platform/'}$channel',
);

Uri _mirrorArtifactUrl(String repository, String tag, String asset) =>
    Uri.parse('$mirrorReleaseOrigin/$repository/releases/download/$tag/$asset');

Uri _githubArtifactUrl(String repository, String tag, String asset) =>
    Uri.parse('https://github.com/$repository/releases/download/$tag/$asset');

String _requiredString(dynamic value) {
  if (value is! String || value.isEmpty || value.length > 512) {
    throw const MirrorReleaseValidationException();
  }
  return value;
}

Uri _requiredUri(dynamic value) {
  if (value is! String || value.length > 2048 || !_isSafeRawPath(value)) {
    throw const MirrorReleaseValidationException();
  }
  final uri = Uri.tryParse(value);
  if (uri == null) throw const MirrorReleaseValidationException();
  return uri;
}

DateTime _parseUtcTimestamp(dynamic value) {
  if (value is! String ||
      !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$')
          .hasMatch(value)) {
    throw const MirrorReleaseValidationException();
  }
  final date = value.substring(0, 10).split('-').map(int.parse).toList();
  final time = value.substring(11, 19).split(':').map(int.parse).toList();
  final parsed = DateTime.tryParse(value);
  if (parsed == null ||
      !parsed.isUtc ||
      parsed.year != date[0] ||
      parsed.month != date[1] ||
      parsed.day != date[2] ||
      parsed.hour != time[0] ||
      parsed.minute != time[1] ||
      parsed.second != time[2]) {
    throw const MirrorReleaseValidationException();
  }
  return parsed;
}

bool _assetMatchesTemplateShape(String asset, MirrorReleasePolicy policy) {
  final prefix = policy.assetTemplate.split('{tag}').first;
  final suffix = policy.assetTemplate.split('{tag}').last;
  if (!asset.startsWith(prefix) || !asset.endsWith(suffix)) return false;
  final tag = asset.substring(prefix.length, asset.length - suffix.length);
  return _fullSemverTag.hasMatch(tag);
}

bool _isExactUri(Uri actual, Uri expected) =>
    actual.toString() == expected.toString() && _isSafeHttpsUri(actual);

bool _isSafeHttpsUri(Uri uri) {
  if (uri.scheme != 'https' || uri.port != 443 || uri.userInfo.isNotEmpty) {
    return false;
  }
  if (uri.query.isNotEmpty || uri.fragment.isNotEmpty) return false;
  return _isSafePath(uri);
}

bool _isSafeRedirectUri(Uri uri) {
  if (uri.scheme != 'https' || uri.port != 443 || uri.userInfo.isNotEmpty) {
    return false;
  }
  if (uri.fragment.isNotEmpty) return false;
  return _isSafePath(uri);
}

bool _isSafePath(Uri uri) => _isSafeRawPath(uri.path);

bool _isSafeRawPath(String value) {
  final path = value.split(RegExp(r'[?#]')).first;
  if (path.contains(r'\') ||
      RegExp(
        r'%2e|%2f|%5c|%(?![0-9a-f]{2})',
        caseSensitive: false,
      ).hasMatch(path)) {
    return false;
  }
  return !path.split('/').any((segment) => segment == '.' || segment == '..');
}

bool _isGithubCdn(Uri uri) =>
    _isSafeRedirectUri(uri) &&
    (uri.host == 'release-assets.githubusercontent.com' ||
        uri.host == 'objects.githubusercontent.com');

Future<void> _cancelSubscription(
  StreamSubscription<List<int>> subscription,
) async {
  try {
    await subscription.cancel().timeout(const Duration(milliseconds: 100));
  } catch (_) {}
}

Future<void> _cancelResponseStream(Stream<List<int>> stream) =>
    _cancelSubscription(stream.listen(null, onError: (Object _) {}));

Future<List<int>> _readBounded(
  Stream<List<int>> stream,
  int maxBytes, {
  int? exactSize,
  String? expectedSha256,
  Duration totalTimeout = const Duration(seconds: 60),
}) async {
  final builder = BytesBuilder(copy: false);
  var length = 0;
  late StreamSubscription<List<int>> subscription;
  Timer? idleTimer;
  Timer? totalTimer;
  final result = Completer<List<int>>();

  void fail(Object error, [StackTrace? stackTrace]) {
    if (result.isCompleted) return;
    idleTimer?.cancel();
    totalTimer?.cancel();
    result.completeError(error, stackTrace ?? StackTrace.current);
    unawaited(_cancelSubscription(subscription));
  }

  void armIdleTimer() {
    idleTimer?.cancel();
    idleTimer = Timer(const Duration(seconds: 30), () {
      fail(TimeoutException('release response idle timeout'));
    });
  }

  subscription = stream.listen(
    (chunk) {
      if (result.isCompleted) return;
      length += chunk.length;
      if (length > maxBytes) {
        fail(const MirrorArtifactIntegrityException('artifact exceeds limit'));
        return;
      }
      builder.add(chunk);
      armIdleTimer();
    },
    onError: (Object error, StackTrace stackTrace) {
      fail(error, stackTrace);
    },
    onDone: () {
      if (result.isCompleted) return;
      idleTimer?.cancel();
      totalTimer?.cancel();
      final bytes = builder.takeBytes();
      if (exactSize != null && length != exactSize) {
        result.completeError(
          MirrorArtifactIntegrityException(
            'artifact size mismatch: expected $exactSize, got $length',
          ),
        );
        return;
      }
      if (expectedSha256 != null &&
          sha256.convert(bytes).toString() != expectedSha256) {
        result.completeError(
          const MirrorArtifactIntegrityException('artifact SHA-256 mismatch'),
        );
        return;
      }
      result.complete(bytes);
    },
    cancelOnError: false,
  );
  armIdleTimer();
  totalTimer = Timer(totalTimeout, () {
    fail(TimeoutException('release response total timeout'));
  });
  return result.future;
}
