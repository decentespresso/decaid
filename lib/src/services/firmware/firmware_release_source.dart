// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/github_request.dart';
import 'package:reaprime/src/services/release_request.dart';

/// The single public repository that publishes firmware releases.
const String firmwareReleaseRepository = 'decentespresso/decent-firmware';

/// Hosts a public release asset may be served from, including GitHub's asset
/// redirect targets. Any other origin is refused rather than followed.
const Set<String> firmwareReleaseAssetHosts = {
  'github.com',
  'api.github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
};

const int _maxDetailLength = 200;

/// Injected bounds for one repository scan.
final class FirmwareReleaseSourceLimits {
  const FirmwareReleaseSourceLimits({
    this.pageSize = 100,
    this.maxScanPages = 4,
    this.maxPageBytes = 256 * 1024,
    this.maxScanBytes = 1024 * 1024,
    this.maxJsonDepth = 24,
    this.maxDescriptorBytes = 128 * 1024,
    this.requestTimeout = const Duration(seconds: 10),
  }) : assert(pageSize > 0 && pageSize <= 100),
       assert(maxScanPages > 0),
       assert(maxPageBytes > 0),
       assert(maxScanBytes >= maxPageBytes),
       assert(maxJsonDepth > 0),
       assert(maxDescriptorBytes > 0);

  /// Releases requested per list page; also the point at which a page without a
  /// continuation is treated as possibly having one.
  final int pageSize;

  /// Page (and therefore request) budget of one scan.
  final int maxScanPages;

  /// Byte bound of one list page.
  final int maxPageBytes;

  /// Byte bound of a whole scan.
  final int maxScanBytes;

  /// Container nesting bound applied before a payload reaches the release model.
  final int maxJsonDepth;

  /// Byte bound of the external descriptor asset.
  final int maxDescriptorBytes;

  /// Time bound of one request, including acquiring its headers and reading
  /// its body.
  ///
  /// There is no separate total scan deadline. One check issues at most
  /// [maxScanPages] page requests plus one descriptor request, and each returns
  /// within this bound plus [releaseCleanupBound] for cancelling a stalled
  /// stream, so a check returns within
  /// `(maxScanPages + 1) * (requestTimeout + releaseCleanupBound)`; 51 s at the
  /// defaults. The abort is internal and per request:
  /// [FirmwareReleaseProvider.check] exposes no cancellation token, so a caller
  /// cannot cancel an in-flight scan.
  final Duration requestTimeout;
}

/// Outcome of one stream check. Only [available] and [nonePublished] are
/// complete answers about the stream; the rest must never be read as current.
enum FirmwareReleaseCheckStatus {
  /// A verified candidate exists for this stream.
  available,

  /// The scan completed and published no release on this stream.
  nonePublished,

  /// The scan did not finish, so nothing can be concluded about the stream.
  incomplete,

  /// The source could not be read at all.
  unavailable,

  /// The stream's newest release was found but its own metadata was rejected.
  failed,
}

/// Named reasons a stream check could not produce a complete answer.
enum FirmwareReleaseCheckIssue {
  pageBudgetExhausted('page_budget_exhausted'),
  pageMalformed('page_malformed'),
  paginationInvalid('pagination_invalid'),
  payloadTooDeep('payload_too_deep'),
  responseTooLarge('response_too_large'),
  timedOut('timed_out'),
  rateLimited('rate_limited'),
  sourceUnavailable('source_unavailable'),
  releaseAmbiguous('release_ambiguous'),
  selectedReleaseMalformed('selected_release_malformed');

  const FirmwareReleaseCheckIssue(this.code);

  final String code;
}

/// Safe, URL-free identity of the release a stream last reported.
///
/// It is everything a stale display needs (repository, release, tag, version,
/// asset ids, lengths and digests) and deliberately nothing more: no descriptor
/// body, no asset URL, no archive bytes and no credential. Evidence carrying it
/// can be shown and recognised, but cannot be handed to acquisition,
/// preparation or activation as if it had just been verified.
final class FirmwareReleaseEvidenceIdentity {
  const FirmwareReleaseEvidenceIdentity({
    required this.repository,
    required this.releaseId,
    required this.releaseTag,
    required this.releaseVersion,
    required this.isPrerelease,
    required this.descriptorAssetId,
    required this.descriptorByteLength,
    required this.descriptorSha256,
    required this.archiveAssetId,
    required this.archiveByteLength,
    required this.archiveSha256,
  });

  final String repository;
  final int releaseId;
  final String releaseTag;
  final FirmwareReleaseVersion releaseVersion;
  final bool isPrerelease;
  final int descriptorAssetId;
  final int descriptorByteLength;
  final String descriptorSha256;
  final int archiveAssetId;
  final int archiveByteLength;
  final String archiveSha256;

  @override
  bool operator ==(Object other) =>
      other is FirmwareReleaseEvidenceIdentity &&
      repository == other.repository &&
      releaseId == other.releaseId &&
      releaseTag == other.releaseTag &&
      releaseVersion == other.releaseVersion &&
      isPrerelease == other.isPrerelease &&
      descriptorAssetId == other.descriptorAssetId &&
      descriptorByteLength == other.descriptorByteLength &&
      descriptorSha256 == other.descriptorSha256 &&
      archiveAssetId == other.archiveAssetId &&
      archiveByteLength == other.archiveByteLength &&
      archiveSha256 == other.archiveSha256;

  @override
  int get hashCode => Object.hash(
    repository,
    releaseId,
    releaseTag,
    releaseVersion,
    isPrerelease,
    descriptorAssetId,
    descriptorByteLength,
    descriptorSha256,
    archiveAssetId,
    archiveByteLength,
    archiveSha256,
  );
}

/// One release pinned for a stream: its immutable identity, its verified
/// descriptor and the exact assets acquisition must fetch.
///
/// The archive itself is not downloaded here; [archiveByteLength] and
/// [archiveSha256] are the descriptor's claims about it.
final class FirmwareReleaseCandidate {
  const FirmwareReleaseCandidate({
    required this.repository,
    required this.releaseId,
    required this.releaseTag,
    required this.releaseVersion,
    required this.isPrerelease,
    required this.descriptorAssetId,
    required this.descriptorUrl,
    required this.descriptorByteLength,
    required this.descriptorSha256,
    required this.archiveAssetId,
    required this.archiveUrl,
    required this.archiveByteLength,
    required this.archiveSha256,
    required this.descriptor,
  });

  final String repository;
  final int releaseId;
  final String releaseTag;
  final FirmwareReleaseVersion releaseVersion;
  final bool isPrerelease;
  final int descriptorAssetId;
  final Uri descriptorUrl;

  /// Byte length and SHA-256 of the descriptor body as fetched, kept identical
  /// when a later scan revalidates it with a 304.
  final int descriptorByteLength;
  final String descriptorSha256;
  final int archiveAssetId;
  final Uri archiveUrl;
  final int archiveByteLength;
  final String archiveSha256;
  final FirmwareReleaseDescriptor descriptor;

  FirmwareReleaseFamily get family => descriptor.tag.family;

  FirmwareReleaseChannel get channel => descriptor.tag.channel;

  /// The safe identity this candidate may leave behind as stale evidence.
  FirmwareReleaseEvidenceIdentity get identity =>
      FirmwareReleaseEvidenceIdentity(
        repository: repository,
        releaseId: releaseId,
        releaseTag: releaseTag,
        releaseVersion: releaseVersion,
        isPrerelease: isPrerelease,
        descriptorAssetId: descriptorAssetId,
        descriptorByteLength: descriptorByteLength,
        descriptorSha256: descriptorSha256,
        archiveAssetId: archiveAssetId,
        archiveByteLength: archiveByteLength,
        archiveSha256: archiveSha256,
      );
}

/// Complete evidence from an earlier scan, kept so a failed check can report
/// what was last known without presenting it as current.
///
/// It carries [FirmwareReleaseEvidenceIdentity] rather than a candidate: stale
/// evidence is for display only, so it never names an asset URL and can never
/// stand in for a fresh, authorizing check.
final class FirmwareReleaseLastKnown {
  const FirmwareReleaseLastKnown({
    required this.status,
    required this.identity,
    required this.checkedAt,
    required this.age,
  });

  /// Either [FirmwareReleaseCheckStatus.available] or
  /// [FirmwareReleaseCheckStatus.nonePublished].
  final FirmwareReleaseCheckStatus status;

  /// The last known release identity, or null when the stream last completed
  /// with nothing published.
  final FirmwareReleaseEvidenceIdentity? identity;
  final DateTime checkedAt;
  final Duration age;
}

/// One stream's completed discovery answer as it may be kept for display after
/// a restart: original observation time and safe identity, nothing else.
final class FirmwareReleaseEvidence {
  const FirmwareReleaseEvidence({
    required this.family,
    required this.channel,
    required this.status,
    required this.checkedAt,
    required this.identity,
  });

  final FirmwareReleaseFamily family;
  final FirmwareReleaseChannel channel;

  /// Either [FirmwareReleaseCheckStatus.available] or
  /// [FirmwareReleaseCheckStatus.nonePublished]; nothing else is a completed
  /// answer about a stream.
  final FirmwareReleaseCheckStatus status;

  /// When the original scan completed, preserved exactly.
  final DateTime checkedAt;
  final FirmwareReleaseEvidenceIdentity? identity;

  bool get isComplete =>
      status == FirmwareReleaseCheckStatus.available ||
      status == FirmwareReleaseCheckStatus.nonePublished;

  /// Whether the status and identity agree: an available answer names a
  /// release, a completed empty stream names none.
  bool get isConsistent =>
      isComplete &&
      (status == FirmwareReleaseCheckStatus.available) == (identity != null);

  /// Age of the evidence measured from its original observation time. A clock
  /// that moved backwards reports zero rather than a negative age.
  Duration ageAt(DateTime now) {
    final age = now.difference(checkedAt);
    return age.isNegative ? Duration.zero : age;
  }
}

/// Injected seam for durable last known discovery evidence.
///
/// Implementations are bounded metadata stores: they keep completed answers
/// only, they never throw on a missing, corrupt or mismatched snapshot, and a
/// failed write must not disturb a fresh result the caller already has.
abstract interface class FirmwareReleaseEvidenceStore {
  Future<FirmwareReleaseEvidence?> restore({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  });

  Future<bool> record(FirmwareReleaseEvidence evidence);
}

/// The result of checking one stream.
final class FirmwareReleaseCheck {
  const FirmwareReleaseCheck({
    required this.family,
    required this.channel,
    required this.status,
    this.candidate,
    this.issue,
    this.detail,
    this.retryAt,
    this.checkedAt,
    this.age,
    this.lastKnown,
  });

  final FirmwareReleaseFamily family;
  final FirmwareReleaseChannel channel;
  final FirmwareReleaseCheckStatus status;
  final FirmwareReleaseCandidate? candidate;
  final FirmwareReleaseCheckIssue? issue;
  final String? detail;
  final DateTime? retryAt;
  final DateTime? checkedAt;
  final Duration? age;
  final FirmwareReleaseLastKnown? lastKnown;

  /// Whether this result answers the stream: a verified candidate or a
  /// completed scan that published nothing.
  bool get isComplete =>
      status == FirmwareReleaseCheckStatus.available ||
      status == FirmwareReleaseCheckStatus.nonePublished;

  /// Whether [lastKnown] is older evidence attached to a failed check.
  bool get isStale => lastKnown != null;
}

/// Bounded, in-memory metadata shared by every stream and by successive
/// [FirmwareReleaseProvider] instances.
///
/// It keeps page continuations, descriptor revalidation state, per-stream last
/// known results and the secondary rate-limit cooldown. Page entries are keyed
/// by the full list-request identity (page size and page number, on the one
/// fixed source), and descriptor entries by release id, descriptor asset id and
/// URL, so neither a reused page nor a reused validator can be read against an
/// identity it was not stored for. Every entry is revalidated against the
/// reading provider's own byte, scan-byte and nesting bounds before reuse. Last
/// known results are keyed by stream alone, which is only sound because the
/// source repository is fixed: they are evidence about that one repository,
/// not about the reader's injected bounds. It is not durable: surviving a
/// restart needs the separately injected [FirmwareReleaseEvidenceStore] and its
/// own lifecycle wiring, which this slice does not provide.
final class FirmwareReleaseMetadataCache {
  FirmwareReleaseMetadataCache({this.maxPages = 8, this.maxDescriptors = 16})
    : assert(maxPages > 0),
      assert(maxDescriptors > 0);

  final int maxPages;
  final int maxDescriptors;

  final _pages = <(int, int), _CachedPage>{};
  final _descriptors = <(int, int, String), _CachedDescriptor>{};
  final _lastKnown = <String, FirmwareReleaseLastKnown>{};
  DateTime? _cooldownUntil;

  int get pageCount => _pages.length;

  int get descriptorCount => _descriptors.length;

  void clear() {
    _pages.clear();
    _descriptors.clear();
    _lastKnown.clear();
    _cooldownUntil = null;
  }

  _CachedPage? _page(int pageSize, int page) => _pages[(pageSize, page)];

  void _storePage(int pageSize, int page, _CachedPage entry) {
    final key = (pageSize, page);
    if (_pages.length >= maxPages && !_pages.containsKey(key)) {
      _pages.remove(_pages.keys.first);
    }
    _pages[key] = entry;
  }

  void _prunePagesAbove(int pageSize, int page) =>
      _pages.removeWhere((key, _) => key.$1 == pageSize && key.$2 > page);

  void _storeDescriptor((int, int, String) key, _CachedDescriptor entry) {
    if (_descriptors.length >= maxDescriptors &&
        !_descriptors.containsKey(key)) {
      _descriptors.remove(_descriptors.keys.first);
    }
    _descriptors[key] = entry;
  }
}

/// Discovers the published firmware release for one of the four independent
/// streams (DE1/Bengle x stable/nightly) from [firmwareReleaseRepository].
///
/// Every check starts from one shared, bounded list scan; selection and
/// verification are per stream. Requests are anonymous, and nothing here is
/// wired into a UI, a schedule or the update lifecycle.
final class FirmwareReleaseProvider {
  FirmwareReleaseProvider({
    required http.Client client,
    FirmwareReleaseMetadataCache? cache,
    FirmwareReleaseSourceLimits limits = const FirmwareReleaseSourceLimits(),
    GithubRateLimit? rateLimit,
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles = const [],
    FirmwareReleaseEvidenceStore? evidenceStore,
  }) : _client = client,
       _cache = cache ?? FirmwareReleaseMetadataCache(),
       _limits = limits,
       _rateLimit = rateLimit ?? GithubRateLimit(),
       _evidenceStore = evidenceStore,
       _imageFormatProfiles = List<FirmwareImageFormatProfile>.unmodifiable(
         imageFormatProfiles,
       ) {
    if (limits.requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
        limits.requestTimeout,
        'limits.requestTimeout',
        'must be positive',
      );
    }
  }

  final http.Client _client;
  final FirmwareReleaseMetadataCache _cache;
  final FirmwareReleaseSourceLimits _limits;
  final GithubRateLimit _rateLimit;
  final FirmwareReleaseEvidenceStore? _evidenceStore;
  final List<FirmwareImageFormatProfile> _imageFormatProfiles;

  Future<_ScanResult>? _inflightScan;

  /// Checks one stream. Never throws for a source or content problem: every
  /// outcome is reported as a status so a caller cannot mistake a failure for a
  /// complete answer.
  ///
  /// This returns on its own: there is no cancellation token, so the caller
  /// cannot abort a scan in flight. The only bounds are the injected page budget
  /// and per-request timeout, documented on
  /// [FirmwareReleaseSourceLimits.requestTimeout].
  ///
  /// A completed answer is also handed to the injected [evidenceStore] so a
  /// later run can display it as stale. Restored evidence is only ever attached
  /// as [FirmwareReleaseCheck.lastKnown] to a failed check of the same stream;
  /// it never becomes [FirmwareReleaseCheck.candidate], never supplies a
  /// validator and never reaches preparation. The store is bounded metadata and
  /// its failure cannot change the result, but a completed check waits for its
  /// write, so store latency is added on top of the network bound above.
  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    final lastKnown = _cache._lastKnown[_streamKey(family, channel)];
    final cooldown = _cache._cooldownUntil;
    if (cooldown != null && clock.now().isBefore(cooldown)) {
      return _failed(
        family,
        channel,
        _Rejection(
          FirmwareReleaseCheckStatus.unavailable,
          FirmwareReleaseCheckIssue.rateLimited,
          'GitHub rate limit active until ${cooldown.toIso8601String()}',
          retryAt: cooldown,
        ),
        await _lastKnownFor(lastKnown, family, channel),
      );
    }

    final scan = await _ensureScan();
    final scanFailure = scan.failure;
    if (scanFailure != null) {
      return _failed(
        family,
        channel,
        scanFailure,
        await _lastKnownFor(lastKnown, family, channel),
      );
    }

    try {
      final candidate = await _selectAndVerify(scan.releases, family, channel);
      final now = clock.now();
      final status = candidate == null
          ? FirmwareReleaseCheckStatus.nonePublished
          : FirmwareReleaseCheckStatus.available;
      final identity = candidate?.identity;
      _cache._lastKnown[_streamKey(family, channel)] = FirmwareReleaseLastKnown(
        status: status,
        identity: identity,
        checkedAt: now,
        age: Duration.zero,
      );
      await _recordEvidence(family, channel, status, now, identity);
      return FirmwareReleaseCheck(
        family: family,
        channel: channel,
        status: status,
        candidate: candidate,
        checkedAt: now,
        age: Duration.zero,
      );
    } on _Rejection catch (rejection) {
      return _failed(
        family,
        channel,
        rejection,
        await _lastKnownFor(lastKnown, family, channel),
      );
    }
  }

  /// The stale evidence a failed check may report: this run's own earlier
  /// answer if there is one, otherwise durable evidence restored for the same
  /// stream. Restored evidence is display data only, so anything it cannot
  /// prove (another stream, an uncompleted status, a status and identity that
  /// disagree) is treated as absent instead of as a cached answer.
  Future<FirmwareReleaseLastKnown?> _lastKnownFor(
    FirmwareReleaseLastKnown? current,
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  ) async {
    if (current != null) return current;
    final store = _evidenceStore;
    if (store == null) return null;
    final FirmwareReleaseEvidence? restored;
    try {
      restored = await store.restore(family: family, channel: channel);
    } catch (_) {
      return null;
    }
    if (restored == null ||
        restored.family != family ||
        restored.channel != channel ||
        !restored.isConsistent) {
      return null;
    }
    return FirmwareReleaseLastKnown(
      status: restored.status,
      identity: restored.identity,
      checkedAt: restored.checkedAt,
      age: restored.ageAt(clock.now()),
    );
  }

  /// Keeps a completed answer for display after a restart. A persistence
  /// failure is deliberately ignored: it must never downgrade a truthful fresh
  /// result the provider just produced.
  Future<void> _recordEvidence(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
    FirmwareReleaseCheckStatus status,
    DateTime checkedAt,
    FirmwareReleaseEvidenceIdentity? identity,
  ) async {
    final store = _evidenceStore;
    if (store == null) return;
    try {
      await store.record(
        FirmwareReleaseEvidence(
          family: family,
          channel: channel,
          status: status,
          checkedAt: checkedAt,
          identity: identity,
        ),
      );
    } catch (_) {
      // A store failure is not a discovery failure.
    }
  }

  Future<_ScanResult> _ensureScan() {
    final inflight = _inflightScan;
    if (inflight != null) return inflight;
    late final Future<_ScanResult> scan;
    scan = _scan().whenComplete(() {
      if (identical(_inflightScan, scan)) _inflightScan = null;
    });
    _inflightScan = scan;
    return scan;
  }

  Future<_ScanResult> _scan() async {
    final releases = <_ListedRelease>[];
    var totalBytes = 0;
    for (var page = 1; page <= _limits.maxScanPages; page++) {
      final cached = _cache._page(_limits.pageSize, page);
      final http.Response response;
      try {
        response = await githubGet(
          _pageUri(page).toString(),
          rateLimit: _rateLimit,
          client: _client,
          headers: {'If-None-Match': ?cached?.etag},
          allowNotModified: cached != null,
          bounds: ReleaseResponseLimits(
            maxBytes: _limits.maxPageBytes,
            timeout: _limits.requestTimeout,
          ),
        );
      } on ReleaseResponseBoundsException catch (error) {
        return _ScanResult.failure(
          _Rejection(
            FirmwareReleaseCheckStatus.incomplete,
            _issueFor(error.reason),
            error.userMessage,
          ),
        );
      } on GithubRequestException catch (error) {
        return _ScanResult.failure(_githubRejection(error));
      } on Exception catch (error) {
        return _ScanResult.failure(_transportRejection(error));
      }

      final http.Response body;
      if (response.statusCode == 304) {
        if (cached == null) {
          return _ScanResult.failure(
            const _Rejection(
              FirmwareReleaseCheckStatus.incomplete,
              FirmwareReleaseCheckIssue.pageMalformed,
              'release page was not modified but was never cached',
            ),
          );
        }
        body = http.Response.bytes(cached.bytes, 200, headers: cached.headers);
      } else {
        body = response;
      }

      if (body.bodyBytes.length > _limits.maxPageBytes) {
        return _ScanResult.failure(
          _Rejection(
            FirmwareReleaseCheckStatus.incomplete,
            FirmwareReleaseCheckIssue.responseTooLarge,
            'release page $page exceeded the page byte budget',
          ),
        );
      }
      totalBytes += body.bodyBytes.length;
      if (totalBytes > _limits.maxScanBytes) {
        return _ScanResult.failure(
          const _Rejection(
            FirmwareReleaseCheckStatus.incomplete,
            FirmwareReleaseCheckIssue.responseTooLarge,
            'release listing exceeded the scan byte budget',
          ),
        );
      }

      final _ParsedPage parsed;
      try {
        parsed = _parsePage(body, page);
      } on _Rejection catch (rejection) {
        return _ScanResult.failure(rejection);
      }
      if (response.statusCode == 200) {
        _cache._storePage(
          _limits.pageSize,
          page,
          _CachedPage(headers: response.headers, bytes: response.bodyBytes),
        );
      }
      releases.addAll(parsed.releases);
      if (!parsed.hasNext) {
        _cache._prunePagesAbove(_limits.pageSize, page);
        return _ScanResult.complete(releases);
      }
      if (page == _limits.maxScanPages) {
        return _ScanResult.failure(
          const _Rejection(
            FirmwareReleaseCheckStatus.incomplete,
            FirmwareReleaseCheckIssue.pageBudgetExhausted,
            'release listing has more pages than the scan budget allows',
          ),
        );
      }
    }
    return _ScanResult.failure(
      const _Rejection(
        FirmwareReleaseCheckStatus.incomplete,
        FirmwareReleaseCheckIssue.pageBudgetExhausted,
        'release listing has more pages than the scan budget allows',
      ),
    );
  }

  Uri _pageUri(int page) => Uri.https(
    'api.github.com',
    '/repos/$firmwareReleaseRepository/releases',
    {'per_page': '${_limits.pageSize}', 'page': '$page'},
  );

  _ParsedPage _parsePage(http.Response response, int page) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException catch (error) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.incomplete,
        FirmwareReleaseCheckIssue.pageMalformed,
        'release page $page is not JSON: ${error.message}',
      );
    }
    _requireDepth(decoded, 'release page $page');
    if (decoded is! List) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.incomplete,
        FirmwareReleaseCheckIssue.pageMalformed,
        'release page $page is not a list',
      );
    }
    final releases = <_ListedRelease>[
      for (var index = 0; index < decoded.length; index++)
        _ListedRelease.parse(decoded[index], index),
    ];
    return _ParsedPage(
      releases: List<_ListedRelease>.unmodifiable(releases),
      hasNext: _hasNextPage(response.headers['link'], page, releases.length),
    );
  }

  bool _hasNextPage(String? link, int page, int releaseCount) {
    if (_linkAdvertisesNext(link, page)) return true;
    return releaseCount >= _limits.pageSize;
  }

  bool _linkAdvertisesNext(String? link, int page) {
    if (link == null || link.trim().isEmpty) return false;
    for (final part in link.split(',')) {
      final rel = RegExp(r'rel\s*=\s*"([^"]*)"').firstMatch(part);
      if (rel == null || rel.group(1) != 'next') continue;
      final advertised = RegExp(r'<([^>]*)>').firstMatch(part);
      final next = advertised == null
          ? null
          : Uri.tryParse(advertised.group(1)!);
      final nextPage = int.tryParse(next?.queryParameters['page'] ?? '');
      final perPage = next?.queryParameters['per_page'];
      if (next == null ||
          next.scheme != 'https' ||
          next.host != 'api.github.com' ||
          next.userInfo.isNotEmpty ||
          nextPage != page + 1 ||
          (perPage != null && perPage != '${_limits.pageSize}')) {
        throw _Rejection(
          FirmwareReleaseCheckStatus.incomplete,
          FirmwareReleaseCheckIssue.paginationInvalid,
          'release page $page advertises an untrusted continuation',
        );
      }
      return true;
    }
    return false;
  }

  Future<FirmwareReleaseCandidate?> _selectAndVerify(
    List<_ListedRelease> releases,
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  ) async {
    final matching = [
      for (final release in releases)
        if (release.isDraft != true &&
            release.parsedTag?.family == family &&
            release.parsedTag?.channel == channel)
          release,
    ];
    if (matching.isEmpty) return null;
    _requireUniqueIdentities(matching);

    var newest = matching.first;
    for (final release in matching.skip(1)) {
      final compared = release.parsedTag!.releaseVersion.compareTo(
        newest.parsedTag!.releaseVersion,
      );
      if (compared > 0) newest = release;
    }
    final ties = [
      for (final release in matching)
        if (!identical(release, newest) &&
            release.parsedTag!.releaseVersion.compareTo(
                  newest.parsedTag!.releaseVersion,
                ) ==
                0)
          release.tag,
    ];
    if (ties.isNotEmpty) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.releaseAmbiguous,
        'releases ${[newest.tag, ...ties].join(', ')} share one SemVer '
        'precedence on ${family.wireName}/${channel.wireName}',
      );
    }

    return _verify(newest, channel);
  }

  void _requireUniqueIdentities(List<_ListedRelease> matching) {
    final tags = <String>{};
    final ids = <int>{};
    for (final release in matching) {
      if (!tags.add(release.tag)) {
        throw _Rejection(
          FirmwareReleaseCheckStatus.failed,
          FirmwareReleaseCheckIssue.releaseAmbiguous,
          'release listing repeats tag "${release.tag}"',
        );
      }
      final id = release.id;
      if (id != null && !ids.add(id)) {
        throw _Rejection(
          FirmwareReleaseCheckStatus.failed,
          FirmwareReleaseCheckIssue.releaseAmbiguous,
          'release listing repeats release id $id',
        );
      }
    }
  }

  Future<FirmwareReleaseCandidate> _verify(
    _ListedRelease release,
    FirmwareReleaseChannel channel,
  ) async {
    final tag = release.parsedTag!;
    Never malformed(String message) => throw _Rejection(
      FirmwareReleaseCheckStatus.failed,
      FirmwareReleaseCheckIssue.selectedReleaseMalformed,
      message,
    );

    if (release.isDraft != false) {
      malformed(
        'release "${tag.value}" is not reported as a published release',
      );
    }
    final releaseId = release.id;
    if (releaseId == null) {
      malformed('release "${tag.value}" has no positive listing id');
    }
    final isPrerelease = release.isPrerelease;
    if (isPrerelease == null) {
      malformed('release "${tag.value}" has no prerelease flag');
    }
    if (isPrerelease != channel.isPrerelease) {
      malformed(
        'release "${tag.value}" prerelease flag $isPrerelease does not match '
        'channel "${channel.wireName}"',
      );
    }
    final listedAssets = release.assets;
    if (listedAssets == null) {
      malformed('release "${tag.value}" lists no assets');
    }
    final assets = _selectedAssets(tag, listedAssets);
    final fetched = await _fetchDescriptor(tag, releaseId, assets.descriptor);
    final FirmwareReleaseDescriptor descriptor;
    try {
      descriptor = FirmwareReleaseDescriptor.fromJson(
        fetched.json,
        imageFormatProfiles: _imageFormatProfiles,
      );
      descriptor.verifySelectedRelease(
        releaseTag: tag.value,
        isPrerelease: isPrerelease,
        assetNames: [for (final asset in assets.all) asset.name],
      );
    } on FirmwareReleaseFormatException catch (error) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'release "${tag.value}" descriptor rejected: ${error.reason.code}',
      );
    }

    final listedDescriptorSize = assets.descriptor.size;
    if (listedDescriptorSize != null &&
        listedDescriptorSize != fetched.byteLength) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'descriptor_asset_size: release "${tag.value}" lists '
        '$listedDescriptorSize bytes but its descriptor asset is '
        '${fetched.byteLength} bytes',
      );
    }

    final listedArchiveSize = assets.archive.size;
    if (listedArchiveSize != null &&
        listedArchiveSize != descriptor.archive.byteLength) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'archive_asset_size: release "${tag.value}" lists $listedArchiveSize '
        'bytes but its descriptor states ${descriptor.archive.byteLength}',
      );
    }

    return FirmwareReleaseCandidate(
      repository: firmwareReleaseRepository,
      releaseId: releaseId,
      releaseTag: tag.value,
      releaseVersion: tag.releaseVersion,
      isPrerelease: isPrerelease,
      descriptorAssetId: assets.descriptor.id,
      descriptorUrl: assets.descriptor.url,
      descriptorByteLength: fetched.byteLength,
      descriptorSha256: fetched.sha256,
      archiveAssetId: assets.archive.id,
      archiveUrl: assets.archive.url,
      archiveByteLength: descriptor.archive.byteLength,
      archiveSha256: descriptor.archive.sha256,
      descriptor: descriptor,
    );
  }

  _SelectedAssets _selectedAssets(
    FirmwareReleaseTag tag,
    List<Object?> listed,
  ) {
    final assets = <_ListedAsset>[
      for (var index = 0; index < listed.length; index++)
        _ListedAsset.parse(listed[index], index),
    ];
    final names = <String>{};
    for (final asset in assets) {
      if (asset.name != tag.archiveFileName &&
          asset.name != tag.descriptorFileName) {
        throw _Rejection(
          FirmwareReleaseCheckStatus.failed,
          FirmwareReleaseCheckIssue.selectedReleaseMalformed,
          'unexpected_asset_name: release "${tag.value}" lists '
          '"${asset.name}"',
        );
      }
      if (!names.add(asset.name)) {
        throw _Rejection(
          FirmwareReleaseCheckStatus.failed,
          FirmwareReleaseCheckIssue.selectedReleaseMalformed,
          'duplicate_asset_name: release "${tag.value}" lists '
          '"${asset.name}" more than once',
        );
      }
    }
    final descriptor = assets
        .where((asset) => asset.name == tag.descriptorFileName)
        .firstOrNull;
    final archive = assets
        .where((asset) => asset.name == tag.archiveFileName)
        .firstOrNull;
    if (descriptor == null || archive == null) {
      final missing = descriptor == null
          ? tag.descriptorFileName
          : tag.archiveFileName;
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'missing_asset_name: release "${tag.value}" does not list "$missing"',
      );
    }
    _requireAssetUrl(descriptor.url, tag, descriptor.name);
    _requireAssetUrl(archive.url, tag, archive.name);
    return _SelectedAssets(
      all: List<_ListedAsset>.unmodifiable(assets),
      descriptor: descriptor,
      archive: archive,
    );
  }

  void _requireAssetUrl(Uri url, FirmwareReleaseTag tag, String name) {
    final expected = [
      ..._repositorySegments,
      'releases',
      'download',
      tag.value,
      name,
    ];
    final matches =
        url.scheme == 'https' &&
        url.host == 'github.com' &&
        url.port == 443 &&
        url.userInfo.isEmpty &&
        !url.hasQuery &&
        !url.hasFragment &&
        const ListEquality<String>().equals(url.pathSegments, expected);
    if (!matches) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'asset_download_url: "$name" is served from $url instead of '
        'https://github.com/${expected.join('/')}',
      );
    }
  }

  List<String> get _repositorySegments => firmwareReleaseRepository.split('/');

  /// Fetches one descriptor under the identity it was listed for. A cached
  /// validator is only ever reused for the exact release id, descriptor asset
  /// id and URL it was stored for, so a listing that changes either id cannot
  /// revalidate another asset's bytes into itself.
  Future<_FetchedDescriptor> _fetchDescriptor(
    FirmwareReleaseTag tag,
    int releaseId,
    _ListedAsset asset,
  ) async {
    final key = (releaseId, asset.id, asset.url.toString());
    final cached = _cache._descriptors[key];
    final http.Response response;
    try {
      response = await releaseBoundedGet(
        _client,
        asset.url,
        headers: {
          'Accept': 'application/octet-stream',
          'If-None-Match': ?cached?.etag,
        },
        allowedHosts: firmwareReleaseAssetHosts,
        limits: ReleaseResponseLimits(
          maxBytes: _limits.maxDescriptorBytes,
          timeout: _limits.requestTimeout,
        ),
      );
    } on ReleaseResponseBoundsException catch (error) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.incomplete,
        _issueFor(error.reason),
        error.userMessage,
      );
    } on http.ClientException catch (error) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.unavailable,
        FirmwareReleaseCheckIssue.sourceUnavailable,
        'asset_download_rejected: ${error.message}',
      );
    }

    if (response.statusCode == 304) {
      if (cached == null) {
        throw _Rejection(
          FirmwareReleaseCheckStatus.failed,
          FirmwareReleaseCheckIssue.selectedReleaseMalformed,
          'release "${tag.value}" descriptor was not modified but was never '
          'cached',
        );
      }
    } else if (response.statusCode == 403 || response.statusCode == 429) {
      final retryAfter = _retryAfter(response.headers['retry-after']);
      final until = retryAfter == null ? null : clock.now().add(retryAfter);
      if (until != null) _cache._cooldownUntil = until;
      throw _Rejection(
        FirmwareReleaseCheckStatus.unavailable,
        FirmwareReleaseCheckIssue.rateLimited,
        'descriptor request for "${tag.value}" was rate limited '
        '(HTTP ${response.statusCode})',
        retryAt: until,
      );
    } else if (response.statusCode != 200) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.unavailable,
        FirmwareReleaseCheckIssue.sourceUnavailable,
        'descriptor request for "${tag.value}" failed with '
        'HTTP ${response.statusCode}',
      );
    }

    final http.Response body = response.statusCode == 304 && cached != null
        ? http.Response.bytes(cached.bytes, 200, headers: cached.headers)
        : response;
    final descriptorBytes = body.bodyBytes;
    if (descriptorBytes.length > _limits.maxDescriptorBytes) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.incomplete,
        FirmwareReleaseCheckIssue.responseTooLarge,
        'release "${tag.value}" descriptor exceeded the descriptor byte '
        'budget',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(descriptorBytes));
    } on FormatException catch (error) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'release "${tag.value}" descriptor is not JSON: ${error.message}',
      );
    }
    _requireDepth(decoded, 'release "${tag.value}" descriptor');
    if (decoded is! Map<String, Object?>) {
      throw _Rejection(
        FirmwareReleaseCheckStatus.failed,
        FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        'release "${tag.value}" descriptor is not an object',
      );
    }
    if (response.statusCode == 200) {
      _cache._storeDescriptor(
        key,
        _CachedDescriptor(headers: response.headers, bytes: descriptorBytes),
      );
    }
    return _FetchedDescriptor(
      json: decoded,
      byteLength: descriptorBytes.length,
      sha256: sha256.convert(descriptorBytes).toString(),
    );
  }

  void _requireDepth(Object? root, String path) {
    final stack = <(Object?, int)>[(root, 1)];
    while (stack.isNotEmpty) {
      final (node, depth) = stack.removeLast();
      if (node is Map) {
        if (depth > _limits.maxJsonDepth) {
          throw _Rejection(
            FirmwareReleaseCheckStatus.incomplete,
            FirmwareReleaseCheckIssue.payloadTooDeep,
            '$path nests deeper than ${_limits.maxJsonDepth} containers',
          );
        }
        for (final value in node.values) {
          stack.add((value, depth + 1));
        }
      } else if (node is List) {
        if (depth > _limits.maxJsonDepth) {
          throw _Rejection(
            FirmwareReleaseCheckStatus.incomplete,
            FirmwareReleaseCheckIssue.payloadTooDeep,
            '$path nests deeper than ${_limits.maxJsonDepth} containers',
          );
        }
        for (final value in node) {
          stack.add((value, depth + 1));
        }
      }
    }
  }

  _Rejection _githubRejection(GithubRequestException error) {
    final retryAt =
        error.resetAt ??
        (error.retryAfter == null ? null : clock.now().add(error.retryAfter!));
    if (error.rateLimited ||
        error.retryAfter != null ||
        error.statusCode == 429) {
      if (retryAt != null) _cache._cooldownUntil = retryAt;
      return _Rejection(
        FirmwareReleaseCheckStatus.unavailable,
        FirmwareReleaseCheckIssue.rateLimited,
        'release listing was rate limited (HTTP ${error.statusCode})',
        retryAt: retryAt,
      );
    }
    return _Rejection(
      FirmwareReleaseCheckStatus.unavailable,
      FirmwareReleaseCheckIssue.sourceUnavailable,
      'release listing failed with HTTP ${error.statusCode}',
    );
  }

  _Rejection _transportRejection(Object error) => _Rejection(
    FirmwareReleaseCheckStatus.unavailable,
    FirmwareReleaseCheckIssue.sourceUnavailable,
    'release listing could not be read: ${error.runtimeType}',
  );

  FirmwareReleaseCheck _failed(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
    _Rejection rejection,
    FirmwareReleaseLastKnown? lastKnown,
  ) => FirmwareReleaseCheck(
    family: family,
    channel: channel,
    status: rejection.status,
    issue: rejection.issue,
    detail: rejection.detail.length <= _maxDetailLength
        ? rejection.detail
        : '${rejection.detail.substring(0, _maxDetailLength)}...',
    retryAt: rejection.retryAt,
    lastKnown: lastKnown == null
        ? null
        : FirmwareReleaseLastKnown(
            status: lastKnown.status,
            identity: lastKnown.identity,
            checkedAt: lastKnown.checkedAt,
            age: _ageOf(lastKnown.checkedAt),
          ),
  );

  Duration _ageOf(DateTime checkedAt) {
    final age = clock.now().difference(checkedAt);
    return age.isNegative ? Duration.zero : age;
  }
}

String _streamKey(
  FirmwareReleaseFamily family,
  FirmwareReleaseChannel channel,
) => '${family.wireName}/${channel.wireName}';

FirmwareReleaseCheckIssue _issueFor(ReleaseResponseBound reason) =>
    switch (reason) {
      ReleaseResponseBound.timedOut => FirmwareReleaseCheckIssue.timedOut,
      ReleaseResponseBound.bodyTooLarge =>
        FirmwareReleaseCheckIssue.responseTooLarge,
    };

Duration? _retryAfter(String? header) {
  final seconds = int.tryParse(header?.trim() ?? '');
  if (seconds == null || seconds <= 0 || seconds > 86400) return null;
  return Duration(seconds: seconds);
}

final class _Rejection implements Exception {
  const _Rejection(this.status, this.issue, this.detail, {this.retryAt});

  final FirmwareReleaseCheckStatus status;
  final FirmwareReleaseCheckIssue issue;
  final String detail;
  final DateTime? retryAt;
}

final class _ScanResult {
  const _ScanResult._(this.releases, this.failure);

  factory _ScanResult.complete(List<_ListedRelease> releases) =>
      _ScanResult._(List<_ListedRelease>.unmodifiable(releases), null);

  factory _ScanResult.failure(_Rejection failure) =>
      _ScanResult._(const <_ListedRelease>[], failure);

  final List<_ListedRelease> releases;
  final _Rejection? failure;
}

final class _ParsedPage {
  const _ParsedPage({required this.releases, required this.hasNext});

  final List<_ListedRelease> releases;
  final bool hasNext;
}

/// One list page as it was returned, kept as bytes so every later reader
/// re-applies its own byte, scan-byte and nesting bounds instead of inheriting
/// the bounds of whichever provider stored it.
final class _CachedPage {
  const _CachedPage({required this.headers, required this.bytes});

  final Map<String, String> headers;
  final List<int> bytes;

  String? get etag => headers['etag'];
}

/// One descriptor body as it was returned, kept as bytes for the same reason as
/// [_CachedPage] and so its size and digest are verifiable across a 304.
final class _CachedDescriptor {
  const _CachedDescriptor({required this.headers, required this.bytes});

  final Map<String, String> headers;
  final List<int> bytes;

  String? get etag => headers['etag'];
}

final class _FetchedDescriptor {
  const _FetchedDescriptor({
    required this.json,
    required this.byteLength,
    required this.sha256,
  });

  final Map<String, Object?> json;
  final int byteLength;
  final String sha256;
}

/// One release from the listing, with only the fields selection needs.
///
/// Per-release metadata stays unvalidated here: a row is only required to name
/// a determinate tag, so a row on another stream, a draft, or a release that is
/// not selected cannot fail the scan. Everything the selected candidate needs
/// is checked when that candidate is verified.
final class _ListedRelease {
  const _ListedRelease({
    required this.id,
    required this.tag,
    required this.isDraft,
    required this.isPrerelease,
    required this.assets,
    required this.parsedTag,
  });

  final int? id;
  final String tag;
  final bool? isDraft;
  final bool? isPrerelease;
  final List<Object?>? assets;
  final FirmwareReleaseTag? parsedTag;

  static _ListedRelease parse(Object? entry, int index) {
    Never undeterminable(String message) => throw _Rejection(
      FirmwareReleaseCheckStatus.incomplete,
      FirmwareReleaseCheckIssue.pageMalformed,
      'release page entry $index $message',
    );

    if (entry is! Map<String, Object?>) {
      undeterminable('is not an object, so its stream cannot be determined');
    }
    final draft = entry['draft'];
    final rawTag = entry['tag_name'];
    final tag = rawTag is String ? rawTag : '';
    if (draft != true && tag.isEmpty) {
      undeterminable('has no tag, so its stream cannot be determined');
    }
    final id = entry['id'];
    final prerelease = entry['prerelease'];
    final assets = entry['assets'];
    return _ListedRelease(
      id: id is int && id > 0 ? id : null,
      tag: tag,
      isDraft: draft is bool ? draft : null,
      isPrerelease: prerelease is bool ? prerelease : null,
      assets: assets is List ? List<Object?>.unmodifiable(assets) : null,
      parsedTag: tag.isEmpty ? null : _tryParseTag(tag),
    );
  }
}

FirmwareReleaseTag? _tryParseTag(String tag) {
  try {
    return FirmwareReleaseTag.parse(tag);
  } on FirmwareReleaseFormatException {
    return null;
  }
}

final class _ListedAsset {
  const _ListedAsset({
    required this.id,
    required this.name,
    required this.url,
    required this.size,
  });

  final int id;
  final String name;
  final Uri url;
  final int? size;

  static _ListedAsset parse(Object? entry, int index) {
    Never malformed(String message) => throw _Rejection(
      FirmwareReleaseCheckStatus.failed,
      FirmwareReleaseCheckIssue.selectedReleaseMalformed,
      'asset entry $index $message',
    );

    if (entry is! Map<String, Object?>) malformed('is not an object');
    final id = entry['id'];
    if (id is! int || id <= 0) malformed('has no positive id');
    final name = entry['name'];
    if (name is! String || name.isEmpty) malformed('has no name');
    final rawUrl = entry['browser_download_url'];
    if (rawUrl is! String) malformed('has no download URL');
    final url = Uri.tryParse(rawUrl);
    if (url == null) malformed('has an unparsable download URL');
    final size = entry['size'];
    if (size != null && (size is! int || size <= 0)) {
      malformed('has no positive size');
    }
    return _ListedAsset(id: id, name: name, url: url, size: size as int?);
  }
}

final class _SelectedAssets {
  const _SelectedAssets({
    required this.all,
    required this.descriptor,
    required this.archive,
  });

  final List<_ListedAsset> all;
  final _ListedAsset descriptor;
  final _ListedAsset archive;
}
