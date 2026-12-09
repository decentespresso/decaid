import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';
import 'package:reaprime/src/services/release_request.dart';

const mirrorReleaseOrigin = 'https://fast.decentespresso.com:443';
const mirrorMetadataMaxBytes = 512 * 1024;
const mirrorArtifactMaxBytes = 64 * 1024 * 1024;
const mirrorRedirectLimit = 5;
const mirrorFreshnessWindow = Duration(hours: 2);
const mirrorFutureSkew = Duration(minutes: 5);

final class MirrorReleasePolicy {
  const MirrorReleasePolicy({
    required this.repository,
    required this.sourceKind,
    required this.platform,
    required this.assetTemplate,
    required this.enabled,
  });

  final String repository;
  final String sourceKind;
  final String platform;
  final String assetTemplate;
  final bool enabled;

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
  }) : _injectedClient = client,
       _now = now ?? clock.now,
       _disabledRepositories = Set.unmodifiable(disabledRepositories),
       _disabledPlatforms = Set.unmodifiable(disabledPlatforms);

  final http.Client? _injectedClient;
  final DateTime Function() _now;
  final String version;
  final Set<String> _disabledRepositories;
  final Set<String> _disabledPlatforms;
  final void Function(String message)? logger;

  Future<MirrorReleaseDescriptor?> resolve({
    required String repository,
    required String sourceKind,
    required String platform,
    required String channel,
    String? asset,
  }) async {
    return _withClient((client) async {
      final policy = _policyFor(repository, sourceKind, platform);
      if (policy == null ||
          !policy.enabled ||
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

      final metadataUrl = _metadataUrl(repository);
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
        );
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

  void close() {}

  void dispose() => close();

  void _validateDescriptorForTransfer(MirrorReleaseDescriptor descriptor) {
    final policy = _policyFor(
      descriptor.repository,
      descriptor.sourceKind,
      descriptor.platform,
    );
    if (policy == null ||
        !policy.enabled ||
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
        descriptor.size > mirrorArtifactMaxBytes) {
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
    if (size is! int || size <= 0 || size > mirrorArtifactMaxBytes) {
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
