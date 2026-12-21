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
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/util/remote_error.dart';

export 'apk_install_coordinator.dart'
    show ApkInstallOutcome, InvalidApkException;

class UpdateInfo {
  final String version;
  final String downloadUrl;
  final String releaseNotes;
  final bool isPrerelease;
  final String tagName;

  UpdateInfo({
    required this.version,
    required this.downloadUrl,
    required this.releaseNotes,
    required this.isPrerelease,
    required this.tagName,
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

  AndroidUpdater({
    required this._owner,
    required this._repo,
    http.Client? httpClient,
    ApkInstaller? apkInstaller,
    bool? platformIsAndroid,
    DateTime Function()? now,
    GithubRateLimit? rateLimit,
    this.credentials,
  }) : _rateLimit = rateLimit ?? GithubRateLimit(now: now),
       _httpClient = httpClient ?? http.Client(),
       _isAndroid = platformIsAndroid ?? Platform.isAndroid,
       _apkInstaller = apkInstaller ?? ApkInstaller();

  String get _releasesUrl =>
      'https://api.github.com/repos/$_owner/$_repo/releases';

  Future<UpdateInfo?> checkForUpdate(
    String currentVersion, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async {
    try {
      _log.info(
        'Checking for updates on $channel channel (current: $currentVersion)',
      );

      final response = await githubGet(
        _releasesUrl,
        rateLimit: _rateLimit,
        client: _httpClient,
        credentials: credentials,
      );

      final releases = json.decode(response.body) as List<dynamic>;

      if (releases.isEmpty) {
        _log.info('No releases found');
        return null;
      }

      final matchingReleases =
          releases
              .map((release) => _parseRelease(release, channel))
              .whereType<UpdateInfo>()
              .toList()
            ..sort(
              (a, b) =>
                  Version.parse(b.version).compareTo(Version.parse(a.version)),
            );

      if (matchingReleases.isEmpty) {
        _log.info('No releases found for $channel channel');
        return null;
      }

      final updateInfo = matchingReleases.first;

      if (_isNewerVersion(updateInfo.version, currentVersion)) {
        _log.info('Update available: ${updateInfo.version}');
        return updateInfo;
      } else {
        _log.info('Already on latest version');
        return null;
      }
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
    var received = 0;
    int? declared;
    try {
      _log.info('Downloading update from ${updateInfo.downloadUrl}');

      final response = await releaseStreamRequest(
        _httpClient,
        Uri.parse(updateInfo.downloadUrl),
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
    final valid = await isDownloadedApkValid(apkPath);
    if (_disposed || generation != _installGeneration) {
      return ApkInstallOutcome.cancelled;
    }
    if (!valid) throw const InvalidApkException();
    final coordinator = _installCoordinator ??= ApkInstallCoordinator(
      _apkInstaller,
    );
    return coordinator.install(apkPath, requestPermission: requestPermission);
  }

  void cancelInstall() {
    _installGeneration++;
    final coordinator = _installCoordinator;
    _installCoordinator = null;
    coordinator?.dispose();
  }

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
    _disposed = true;
    cancelInstall();
    _httpClient.close();
  }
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
