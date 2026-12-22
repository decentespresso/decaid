import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:uuid/uuid.dart';
import 'package:reaprime/src/services/apk_installer.dart';
import 'package:reaprime/src/services/apk_install_coordinator.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/github_request.dart';
import 'package:reaprime/src/services/mirror_apk_transfer.dart';
import 'package:reaprime/src/services/mirror_release_resolver.dart';
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/util/remote_error.dart';

export 'apk_install_coordinator.dart'
    show ApkInstallOutcome, InvalidApkException;

const _mirrorRepository = 'decentespresso/decaid';
const _mirrorSourceKind = 'app release';
const _mirrorPlatform = 'android';
final githubReleaseDiscoveryLimits = ReleaseResponseLimits(
  maxBytes: 8 * 1024 * 1024,
  timeout: const Duration(seconds: 15),
);

class UpdateInfo {
  final String version;
  final String downloadUrl;
  final String releaseNotes;
  final bool isPrerelease;
  final String tagName;
  final MirrorReleaseDescriptor? mirrorDescriptor;

  UpdateInfo({
    required this.version,
    required this.downloadUrl,
    required this.releaseNotes,
    required this.isPrerelease,
    required this.tagName,
    this.mirrorDescriptor,
  });

  factory UpdateInfo.fromGitHubRelease(Map<String, dynamic> json) {
    final tagName = json['tag_name'] as String;
    final version = tagName.startsWith('v') ? tagName.substring(1) : tagName;

    final assets = json['assets'] as List<dynamic>;
    final apkAsset = assets.firstWhere(
      (asset) => (asset['name'] as String).endsWith('.apk'),
      orElse: () => throw Exception('No APK found in release'),
    );

    return UpdateInfo(
      version: version,
      downloadUrl: apkAsset['browser_download_url'] as String,
      releaseNotes: json['body'] as String? ?? '',
      isPrerelease: json['prerelease'] as bool,
      tagName: tagName,
    );
  }
}

class UpdateCheckException extends GithubRequestException {
  UpdateCheckException(
    super.message, {
    super.statusCode,
    super.rateLimited,
    super.resetAt,
    super.credentialRejected,
    super.userMessageOverride,
  });
}

enum UpdateChannel { stable, beta }

class AndroidUpdater {
  final Logger _log = Logger('AndroidUpdater');
  final String _owner;
  final String _repo;
  final http.Client _httpClient;
  final ApkInstaller _apkInstaller;
  final bool _isAndroid;
  ApkInstallCoordinator? _installCoordinator;
  int _installGeneration = 0;
  bool _disposed = false;
  final GithubRateLimit _rateLimit;
  final GithubCredentialProvider? credentials;
  final MirrorReleaseResolver _mirrorResolver;
  final bool _ownsMirrorResolver;
  final Set<Completer<void>> _activeDownloads = {};
  final Set<Completer<void>> _cancellations = {};
  final Map<String, MirrorReleaseDescriptor> _mirrorArtifacts = {};
  static final RegExp _mirrorDigestPattern = RegExp(r'^[0-9a-f]{64}$');

  AndroidUpdater({
    required this._owner,
    required this._repo,
    http.Client? httpClient,
    ApkInstaller? apkInstaller,
    bool? platformIsAndroid,
    DateTime Function()? now,
    GithubRateLimit? rateLimit,
    MirrorReleaseResolver? mirrorResolver,
    this.credentials,
  }) : _rateLimit = rateLimit ?? GithubRateLimit(now: now),
       _httpClient = httpClient ?? http.Client(),
       _isAndroid = platformIsAndroid ?? Platform.isAndroid,
       _apkInstaller = apkInstaller ?? ApkInstaller(),
       _ownsMirrorResolver = mirrorResolver == null,
       _mirrorResolver =
           mirrorResolver ??
           MirrorReleaseResolver(client: httpClient, now: now);

  String get _releasesUrl =>
      'https://api.github.com/repos/$_owner/$_repo/releases';

  Future<UpdateInfo?> checkForUpdate(
    String currentVersion, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async {
    try {
      if (_disposed) return null;
      _log.info(
        'Checking for updates on $channel channel (current: $currentVersion)',
      );

      var mirrorAttempted = false;
      MirrorReleaseDescriptor? mirrorAlternative;
      if (_mirrorEligible) {
        final resolution = await _resolveMirrorDescriptor(channel);
        mirrorAttempted = resolution.attempted;
        if (_disposed) return null;
        final descriptor = resolution.descriptor;
        if (descriptor != null) {
          final updateInfo = _updateInfoFromMirror(descriptor);
          final isNewer = _isNewerVersion(updateInfo.version, currentVersion);
          if (resolution.requestedChannelResolved) {
            if (isNewer) {
              _log.info('Update available from mirror: ${updateInfo.version}');
              return updateInfo;
            }
            _log.info('Already on latest version');
            return null;
          }
          if (isNewer) mirrorAlternative = descriptor;
        }
      }
      if (_disposed) return null;

      UpdateInfo? githubUpdate;
      try {
        final response = await githubGet(
          _releasesUrl,
          rateLimit: _rateLimit,
          client: _httpClient,
          credentials: credentials,
          bounds: mirrorAttempted ? githubReleaseDiscoveryLimits : null,
        );

        final releases = json.decode(response.body) as List<dynamic>;

        if (releases.isEmpty) {
          _log.info('No releases found');
        } else {
          final matchingReleases =
              releases
                  .map((release) => _parseRelease(release, channel))
                  .whereType<UpdateInfo>()
                  .toList()
                ..sort(
                  (a, b) =>
                      Version.parse(b.version)
                          .compareTo(Version.parse(a.version)),
                );

          if (matchingReleases.isEmpty) {
            _log.info('No releases found for $channel channel');
          } else {
            githubUpdate = matchingReleases.first;
          }
        }
      } catch (error, stackTrace) {
        if (mirrorAlternative != null && !_disposed) {
          _log.warning(
            'GitHub discovery failed; keeping valid mirror alternative',
            error,
            stackTrace,
          );
          return _updateInfoFromMirror(mirrorAlternative);
        }
        rethrow;
      }
      if (_disposed) return null;

      if (mirrorAlternative != null) {
        final alternative = _updateInfoFromMirror(mirrorAlternative);
        if (githubUpdate == null ||
            !_isNewerVersion(githubUpdate.version, alternative.version)) {
          _log.info('Update available from mirror: ${alternative.version}');
          return alternative;
        }
        _log.info('Update available: ${githubUpdate.version}');
        return githubUpdate;
      }

      if (githubUpdate == null) return null;

      if (_isNewerVersion(githubUpdate.version, currentVersion)) {
        _log.info('Update available: ${githubUpdate.version}');
        return githubUpdate;
      }
      _log.info('Already on latest version');
      return null;
    } on GithubRequestException catch (e, stackTrace) {
      _log.severe('Error checking for updates', e, stackTrace);
      throw UpdateCheckException(
        e.message,
        statusCode: e.statusCode,
        rateLimited: e.rateLimited,
        resetAt: e.resetAt,
        credentialRejected: e.credentialRejected,
        userMessageOverride: e.userMessage,
      );
    } catch (e, stackTrace) {
      _log.severe('Error checking for updates', e, stackTrace);
      rethrow;
    }
  }

  Future<String> downloadUpdate(
    UpdateInfo updateInfo, {
    Function(double progress)? onProgress,
    Directory? cacheDir,
  }) async {
    final mirrorDescriptor = updateInfo.mirrorDescriptor;
    if (mirrorDescriptor != null) {
      return _downloadMirrorUpdate(
        mirrorDescriptor,
        onProgress: onProgress,
        cacheDir: cacheDir,
      );
    }
    var received = 0;
    int? declared;
    try {
      _log.info('Downloading update from ${updateInfo.downloadUrl}');

      final bounded = _boundedApkFallbackEnabled;
      final response = await releaseStreamRequest(
        _httpClient,
        Uri.parse(updateInfo.downloadUrl),
        requestTimeout: bounded ? mirrorApkIdleTimeout : null,
        bodyIdleTimeout: bounded ? mirrorApkIdleTimeout : null,
        totalTimeout: bounded ? mirrorApkTotalTimeout : null,
        maxResponseBodyBytes: bounded ? mirrorApkArtifactMaxBytes : null,
        cancelResponseBodyOnRejection: bounded,
      );

      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw remoteHttpError(response.statusCode);
      }

      final total = response.contentLength;
      declared = total;
      final dir = cacheDir ?? await getTemporaryDirectory();
      final apkPath = '${dir.path}/update_${updateInfo.version}.apk';
      final partialFile = File('$apkPath.${const Uuid().v4()}.part');

      try {
        final output = await partialFile.open(mode: FileMode.write);
        final digestSink = _DigestSink();
        final digestInput = sha256.startChunkedConversion(digestSink);
        String? digest;
        try {
          await for (final chunk in response.stream) {
            if (total != null && received + chunk.length > total) {
              throw const HttpException('APK download exceeds Content-Length');
            }
            await output.writeFrom(chunk);
            digestInput.add(chunk);
            received += chunk.length;
            if (onProgress != null && total != null && total > 0) {
              onProgress(received / total);
            }
          }
          if (total != null && received != total) {
            throw const HttpException('Incomplete APK download');
          }
          digestInput.close();
          digest = digestSink.value.toString();
          await output.flush();
        } finally {
          await output.close();
        }
        await partialFile.rename(apkPath);
        _log.info(
          'Downloaded update: bytes=$received '
          'declaredBytes=${total ?? 'unknown'} sha256=$digest',
        );
      } finally {
        if (await partialFile.exists()) {
          await partialFile.delete();
        }
      }
      return apkPath;
    } catch (e, stackTrace) {
      _log.warning(
        'APK download failed: receivedBytes=$received '
        'declaredBytes=${declared ?? 'unknown'}',
      );
      _log.severe('Error downloading update', e, stackTrace);
      rethrow;
    }
  }

  Future<String> _downloadMirrorUpdate(
    MirrorReleaseDescriptor descriptor, {
    Function(double progress)? onProgress,
    Directory? cacheDir,
  }) async {
    var received = 0;
    int? declared;
    try {
      if (_disposed) throw const MirrorApkTransferCancelledException();
      _log.info('Downloading update from ${descriptor.mirrorUrl}');
      final dir = cacheDir ?? await getTemporaryDirectory();
      final apkPath = _mirrorCachePath(dir, descriptor);
      final abort = Completer<void>();
      _activeDownloads.add(abort);
      if (_disposed && !abort.isCompleted) abort.complete();
      try {
        final result = await _mirrorResolver.downloadApkToFile(
          descriptor,
          destinationPath: apkPath,
          onProgress: onProgress,
          abortTrigger: abort.future,
        );
        if (_disposed) {
          throw const MirrorApkTransferCancelledException();
        }
        _mirrorArtifacts[result.path] = descriptor;
        received = result.bytes;
        declared = descriptor.size;
        _log.info(
          'Downloaded update: bytes=$received '
          'declaredBytes=$declared sha256=${result.sha256}',
        );
        return result.path;
      } finally {
        _activeDownloads.remove(abort);
      }
    } catch (e, stackTrace) {
      _log.warning(
        'APK download failed: receivedBytes=$received '
        'declaredBytes=${declared ?? 'unknown'}',
      );
      _log.severe('Error downloading update', e, stackTrace);
      rethrow;
    }
  }

  String _mirrorCachePath(Directory dir, MirrorReleaseDescriptor descriptor) {
    final digest = _mirrorDigestPattern.hasMatch(descriptor.sha256)
        ? descriptor.sha256
        : 'invalid';
    return '${dir.path}/mirror_update_$digest.apk';
  }

  Future<MirrorCachedApkStatus> _verifyMirrorArtifact(
    String apkPath, {
    Future<void>? abortTrigger,
  }) async {
    final descriptor = _mirrorArtifacts[apkPath];
    if (descriptor == null) return MirrorCachedApkStatus.valid;
    final status = await verifyCachedMirrorApk(
      File(apkPath),
      expectedSize: descriptor.size,
      expectedSha256: descriptor.sha256,
      abortTrigger: abortTrigger,
    );
    if (status == MirrorCachedApkStatus.invalid) {
      _log.warning('Mirror APK integrity mismatch; discarding cached file');
    }
    return status;
  }

  Completer<void> _registerCancellation() {
    final cancellation = Completer<void>();
    if (_disposed) {
      cancellation.complete();
    } else {
      _cancellations.add(cancellation);
    }
    return cancellation;
  }

  void _releaseCancellation(Completer<void> cancellation) {
    _cancellations.remove(cancellation);
  }

  void _cancelActiveOperations() {
    for (final cancellation in _cancellations.toList(growable: false)) {
      if (!cancellation.isCompleted) cancellation.complete();
    }
    _cancellations.clear();
  }

  Future<bool> canInstallPackages() async =>
      _isAndroid && await _apkInstaller.canInstallPackages();

  Future<bool> isDownloadedApkValid(String path) =>
      _apkInstaller.isValidApk(path);

  Future<ApkInstallOutcome> installUpdate(
    String apkPath, {
    bool requestPermission = true,
  }) async {
    if (!_isAndroid) {
      throw UnsupportedError('APK installation is only supported on Android');
    }
    if (_disposed) return ApkInstallOutcome.cancelled;
    final generation = _installGeneration;
    final cancellation = _registerCancellation();
    bool cancelledNow() =>
        _disposed ||
        cancellation.isCompleted ||
        generation != _installGeneration;
    try {
      final mirrorStatus = await _verifyMirrorArtifact(
        apkPath,
        abortTrigger: cancellation.future,
      );
      if (cancelledNow()) return ApkInstallOutcome.cancelled;
      if (mirrorStatus == MirrorCachedApkStatus.cancelled) {
        return ApkInstallOutcome.cancelled;
      }
      if (mirrorStatus == MirrorCachedApkStatus.invalid) {
        throw const MirrorArtifactIntegrityException(
          'cached artifact does not match the release descriptor',
        );
      }
      final valid = await isDownloadedApkValid(apkPath);
      if (cancelledNow()) return ApkInstallOutcome.cancelled;
      if (!valid) throw const InvalidApkException();
      final coordinator = _installCoordinator ??= ApkInstallCoordinator(
        _MirrorVerifyingApkInstaller(_apkInstaller, this),
      );
      try {
        return await coordinator.install(
          apkPath,
          requestPermission: requestPermission,
        );
      } on _MirrorInstallCancelledException {
        return ApkInstallOutcome.cancelled;
      }
    } finally {
      _releaseCancellation(cancellation);
    }
  }

  void cancelInstall() {
    _installGeneration++;
    _cancelActiveOperations();
    final coordinator = _installCoordinator;
    _installCoordinator = null;
    coordinator?.dispose();
  }

  bool get _mirrorEligible =>
      _isAndroid && _owner == 'decentespresso' && _repo == 'decaid';

  bool get _boundedApkFallbackEnabled =>
      _mirrorEligible &&
      _mirrorResolver.isApkRoutingEnabled(
        repository: _mirrorRepository,
        sourceKind: _mirrorSourceKind,
        platform: _mirrorPlatform,
      );

  Future<
    ({
      MirrorReleaseDescriptor? descriptor,
      bool attempted,
      bool requestedChannelResolved,
    })
  >
  _resolveMirrorDescriptor(UpdateChannel channel) async {
    final channels = channel == UpdateChannel.beta
        ? const ['beta', 'stable']
        : const ['stable'];
    final candidates = <MirrorReleaseDescriptor>[];
    var attempted = false;
    var requestedChannelResolved = false;
    for (final mirrorChannel in channels) {
      if (_disposed) break;
      try {
        final descriptor = await _mirrorResolver.resolve(
          repository: _mirrorRepository,
          sourceKind: _mirrorSourceKind,
          platform: _mirrorPlatform,
          channel: mirrorChannel,
          onDiscoveryAttempt: () {
            attempted = true;
          },
        );
        if (descriptor != null) {
          candidates.add(descriptor);
          if (mirrorChannel == channel.name) requestedChannelResolved = true;
        }
      } catch (error, stackTrace) {
        _log.warning(
          'Mirror release discovery failed for $mirrorChannel',
          error,
          stackTrace,
        );
      }
    }
    MirrorReleaseDescriptor? selected;
    Version? selectedVersion;
    for (final descriptor in candidates) {
      final Version version;
      try {
        version = Version.parse(_versionFromTag(descriptor.tag));
      } catch (error, stackTrace) {
        _log.warning(
          'Skipping invalid mirror release version',
          error,
          stackTrace,
        );
        continue;
      }
      if (selectedVersion == null || version.compareTo(selectedVersion) > 0) {
        selected = descriptor;
        selectedVersion = version;
      }
    }
    if (selected != null) {
      _log.info('Resolved ${selected.channel} mirror release ${selected.tag}');
    }
    return (
      descriptor: selected,
      attempted: attempted,
      requestedChannelResolved: requestedChannelResolved,
    );
  }

  UpdateInfo _updateInfoFromMirror(MirrorReleaseDescriptor descriptor) {
    return UpdateInfo(
      version: _versionFromTag(descriptor.tag),
      downloadUrl: descriptor.githubUrl.toString(),
      releaseNotes: descriptor.body,
      isPrerelease: descriptor.prerelease,
      tagName: descriptor.tag,
      mirrorDescriptor: descriptor,
    );
  }

  String _versionFromTag(String tag) =>
      tag.startsWith('v') ? tag.substring(1) : tag;

  UpdateInfo? _parseRelease(Object? release, UpdateChannel channel) {
    try {
      final json = release as Map<String, dynamic>;
      final isPrerelease = json['prerelease'] as bool;
      if (channel == UpdateChannel.stable && isPrerelease) return null;
      final update = UpdateInfo.fromGitHubRelease(json);
      Version.parse(update.version);
      return update;
    } catch (e) {
      _log.warning('Skipping unsupported GitHub release: $e');
      return null;
    }
  }

  bool _isNewerVersion(String newVersion, String currentVersion) {
    try {
      return Version.parse(newVersion)
              .compareTo(Version.parse(currentVersion)) >
          0;
    } catch (e) {
      _log.warning('Error comparing versions: $e');
      return false;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final abort in _activeDownloads.toList(growable: false)) {
      if (!abort.isCompleted) abort.complete();
    }
    _activeDownloads.clear();
    _mirrorArtifacts.clear();
    if (_ownsMirrorResolver) _mirrorResolver.close();
    cancelInstall();
    _httpClient.close();
  }
}

class _MirrorInstallCancelledException implements Exception {
  const _MirrorInstallCancelledException();
}

class _MirrorVerifyingApkInstaller extends ApkInstaller {
  _MirrorVerifyingApkInstaller(this._delegate, this._updater);

  final ApkInstaller _delegate;
  final AndroidUpdater _updater;

  @override
  Future<bool> isValidApk(String path) => _delegate.isValidApk(path);

  @override
  Future<bool> installApk(String apkPath) async {
    final generation = _updater._installGeneration;
    final cancellation = _updater._registerCancellation();
    bool cancelledNow() =>
        _updater._disposed ||
        cancellation.isCompleted ||
        generation != _updater._installGeneration;
    try {
      final status = await _updater._verifyMirrorArtifact(
        apkPath,
        abortTrigger: cancellation.future,
      );
      if (cancelledNow() || status == MirrorCachedApkStatus.cancelled) {
        throw const _MirrorInstallCancelledException();
      }
      if (status == MirrorCachedApkStatus.invalid) {
        throw const MirrorArtifactIntegrityException(
          'cached artifact does not match the release descriptor',
        );
      }
      if (cancelledNow()) throw const _MirrorInstallCancelledException();
      return await _delegate.installApk(apkPath);
    } finally {
      _updater._releaseCancellation(cancellation);
    }
  }

  @override
  Future<bool> canInstallPackages() => _delegate.canInstallPackages();

  @override
  Future<void> requestInstallPermission() =>
      _delegate.requestInstallPermission();
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest event) {
    value = event;
  }

  @override
  void close() {}
}
