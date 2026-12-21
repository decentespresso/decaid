// ignore_for_file: prefer_initializing_formals

/// Bounded acquisition and verification of one pinned firmware package.
///
/// Supported archive forms, the whole of what a producer may publish here: a
/// single-disk, non-ZIP64 archive with no archive comment, exactly one central
/// directory that ends at its end record and no entry comment; exactly two
/// regular-file entries, the root `manifest.json` and the one image path the
/// manifest names; stored or deflated payloads with no data descriptor, no
/// encryption, no symbolic link, no directory entry, no ZIP64 field and no
/// ZIP64 end-of-central-directory framing; extra fields framed as header-id and
/// size pairs in both the local header and the central directory; printable-
/// ASCII `/`-separated relative names whose local header agrees with the central
/// directory on name, flags, method, CRC and sizes, laid out so that the local
/// headers and their payloads tile the region before the central directory in
/// that order, with no gap, no overlap and nothing in front of the first one.
///
/// Every other form is rejected with its own named reason rather than repaired:
/// extra or duplicate entries, nested or missing root manifest, absolute or
/// escaping names, other compression methods, ZIP64, split archives, trailing
/// or unaccounted bytes, overlapping spans, a second end record and any size,
/// CRC or metadata inconsistency. Support for a further form is a producer
/// decision with evidence, not a permissive fallback.
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/release_request.dart';

/// Name of the single manifest entry at the root of a firmware archive.
const String firmwarePackageManifestEntryName = 'manifest.json';

/// Injection bounds for one package acquisition.
///
/// The archive, manifest, entry and output caps are the values this slice can
/// defend; they are not a producer contract and remain a maintainer decision
/// once real artifacts exist. Every cap is applied to actual bytes, never to a
/// size the archive reports about itself.
final class FirmwarePackageLimits {
  const FirmwarePackageLimits({
    this.maxArchiveBytes = 16 * 1024 * 1024,
    this.maxManifestBytes = 128 * 1024,
    this.maxManifestDepth = 24,
    this.maxImageBytes = 8 * 1024 * 1024,
    this.maxTotalUncompressedBytes = 9 * 1024 * 1024,
    this.maxEntries = 16,
    this.maxParseBytes = 64 * 1024 * 1024,
    this.requestTimeout = const Duration(seconds: 30),
  }) : assert(maxArchiveBytes > 0),
       assert(maxManifestBytes > 0),
       assert(maxManifestDepth > 0),
       assert(maxImageBytes > 0),
       assert(maxTotalUncompressedBytes > 0),
       assert(maxEntries > 0),
       assert(maxParseBytes >= maxArchiveBytes);

  /// Bytes this acquirer will buffer for one archive, including any redirect
  /// hop, before the archive declared by the descriptor is even considered.
  final int maxArchiveBytes;

  /// Bytes the extracted root manifest may emit.
  final int maxManifestBytes;

  /// Container nesting the root manifest may declare, checked before the
  /// manifest model parses it.
  final int maxManifestDepth;

  /// Bytes the extracted image entry may emit.
  final int maxImageBytes;

  /// Bytes every entry of one archive may emit together, manifest included.
  final int maxTotalUncompressedBytes;

  /// Entries the central directory may declare.
  final int maxEntries;

  /// Bytes the central directory parse may read from the archive.
  final int maxParseBytes;

  /// Time bound of the whole archive transfer, redirects included. A transfer
  /// that cannot finish inside it is abandoned, not resumed.
  final Duration requestTimeout;
}

/// Outcome of one acquisition. Only [verified] carries image bytes.
enum FirmwarePackageStatus { verified, rejected, cancelled }

/// Named reasons a package could not be verified, so a caller can report the
/// specific check that failed instead of a generic "corrupt download".
enum FirmwarePackageRejection {
  pinnedCandidateMismatch('pinned_candidate_mismatch'),
  archiveUnavailable('archive_unavailable'),
  archiveTimedOut('archive_timed_out'),
  archiveTooLarge('archive_too_large'),
  archiveLengthMismatch('archive_length_mismatch'),
  archiveDigestMismatch('archive_digest_mismatch'),
  archiveNotSupported('archive_not_supported'),
  tooManyEntries('too_many_entries'),
  duplicateEntryName('duplicate_entry_name'),
  invalidEntryName('invalid_entry_name'),
  unsupportedEntryKind('unsupported_entry_kind'),
  encryptedEntry('encrypted_entry'),
  unsupportedEntryFlags('unsupported_entry_flags'),
  unsupportedEntryCompression('unsupported_entry_compression'),
  entryMetadataMismatch('entry_metadata_mismatch'),
  entryTooLarge('entry_too_large'),
  totalUncompressedTooLarge('total_uncompressed_too_large'),
  crcMismatch('crc_mismatch'),
  unexpectedArchiveInventory('unexpected_archive_inventory'),
  manifestTooLarge('manifest_too_large'),
  manifestTooDeep('manifest_too_deep'),
  manifestRejected('manifest_rejected'),
  manifestMismatch('manifest_mismatch'),
  imageLengthMismatch('image_length_mismatch'),
  imageDigestMismatch('image_digest_mismatch'),
  unsupportedImageFormat('unsupported_image_format'),
  invalidImageHeader('invalid_image_header');

  const FirmwarePackageRejection(this.code);

  final String code;

  @override
  String toString() => code;
}

/// The only image bytes a caller may hand to a machine: the archive, its
/// manifest, the image length, the image digest and the family header have all
/// been verified against the pinned candidate.
///
/// It writes nothing and creates no filesystem entry, so an archive-supplied
/// name never becomes a path. A later slice may stage these bytes on disk;
/// staging and storage failures are that slice's concern and cannot be
/// reported as a download or archive defect. The bytes are held in memory and
/// owned by this object: [copyImageBytes] returns an independent copy so no
/// caller can mutate the verified image.
final class FirmwareVerifiedPackage {
  FirmwareVerifiedPackage._({
    required this.candidate,
    required this.manifest,
    required Uint8List imageBytes,
    required this.archiveByteLength,
    required this.archiveSha256,
  }) : _imageBytes = imageBytes;

  /// The pinned candidate these bytes were verified against. Never reselected.
  final FirmwareReleaseCandidate candidate;

  /// The archive's root manifest, proven identical to the descriptor's.
  final FirmwareReleaseManifest manifest;

  final int archiveByteLength;
  final String archiveSha256;
  final Uint8List _imageBytes;

  FirmwareReleaseArtifact get artifact => manifest.artifact;

  String get imagePath => artifact.imagePath;

  int get imageByteLength => _imageBytes.length;

  String get imageSha256 => artifact.sha256;

  int get imageBuild => artifact.build;

  String get machineFamily => artifact.machineFamily.wireName;

  String get releaseTag => candidate.releaseTag;

  FirmwareReleaseFamily get family => candidate.family;

  FirmwareReleaseChannel get channel => candidate.channel;

  Uint8List copyImageBytes() => Uint8List.fromList(_imageBytes);
}

/// The result of one acquisition. A rejected or cancelled result never carries
/// a package, so partial or unverified bytes cannot be mistaken for an image.
final class FirmwarePackageResult {
  const FirmwarePackageResult._({
    required this.status,
    this.rejection,
    this.detail,
    this.package,
  });

  const FirmwarePackageResult.verified(FirmwareVerifiedPackage package)
    : this._(status: FirmwarePackageStatus.verified, package: package);

  const FirmwarePackageResult.cancelled()
    : this._(status: FirmwarePackageStatus.cancelled);

  factory FirmwarePackageResult.rejected(
    FirmwarePackageRejection rejection,
    String detail,
  ) => FirmwarePackageResult._(
    status: FirmwarePackageStatus.rejected,
    rejection: rejection,
    detail: detail.length <= _maxDetailLength
        ? detail
        : '${detail.substring(0, _maxDetailLength)}...',
  );

  final FirmwarePackageStatus status;
  final FirmwarePackageRejection? rejection;
  final String? detail;
  final FirmwareVerifiedPackage? package;

  bool get isVerified => status == FirmwarePackageStatus.verified;
}

/// Family and image-format specific validation of the bytes a package carries,
/// injected so this service never interprets a machine format itself.
///
/// No profile ships from this library: a package whose family and format have
/// no profile is rejected as [FirmwarePackageRejection.unsupportedImageFormat],
/// so no unreviewed format is accepted by default.
abstract interface class FirmwareImageHeaderProfile {
  FirmwareReleaseFamily get family;

  String get imageFormat;

  /// Establishes the public header named by the artifact's format, throwing
  /// [FirmwareImageHeaderRejected] (or any error) when [image] is not this
  /// format's normal application image. The throw is reported as
  /// [FirmwarePackageRejection.invalidImageHeader]; the caller cannot override
  /// it. What the throw carries is not reported, so a profile message never
  /// reaches a result; the bytes handed in are a detached copy, so writing to
  /// them changes nothing this acquirer later hands out.
  void validateImageHeader(Uint8List image);
}

/// Rejection a [FirmwareImageHeaderProfile] can throw for a specific reason.
final class FirmwareImageHeaderRejected implements Exception {
  const FirmwareImageHeaderRejected(this.message);

  final String message;

  @override
  String toString() => 'FirmwareImageHeaderRejected: $message';
}

/// Acquires and verifies one pinned firmware package, dark and un-wired: no
/// route, schedule, settings key, filesystem write or device dispatch.
///
/// Only [acquire] touches the network, anonymously, and only the exact archive
/// URL carried by the pinned candidate. Length and SHA-256 of the transferred
/// archive are checked before any ZIP structure is parsed; the archive's
/// inventory, its manifest, the manifest's agreement with the descriptor, the
/// image length and digest, and finally the injected family header are checked
/// before any bytes are handed out.
///
/// The image variant is the manifest's normal application variant, which the
/// release model validated. Nothing here infers a normal, factory or
/// bootloader variant from archive contents or an image that a family reports
/// as encrypted.
final class FirmwarePackageAcquirer {
  FirmwarePackageAcquirer({
    required http.Client client,
    FirmwarePackageLimits limits = const FirmwarePackageLimits(),
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles = const [],
    Iterable<FirmwareImageHeaderProfile> imageHeaderProfiles = const [],
  }) : _client = client,
       _limits = limits,
       _imageFormatProfiles = List<FirmwareImageFormatProfile>.unmodifiable(
         imageFormatProfiles,
       ),
       _imageHeaderProfiles = List<FirmwareImageHeaderProfile>.unmodifiable(
         imageHeaderProfiles,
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
  final FirmwarePackageLimits _limits;
  final List<FirmwareImageFormatProfile> _imageFormatProfiles;
  final List<FirmwareImageHeaderProfile> _imageHeaderProfiles;

  /// Downloads the exact archive [candidate] pins, then verifies it with
  /// [verifyArchive]. Never throws for a source or content problem.
  ///
  /// [cancellation] completes when the caller gives up. The transfer is then
  /// aborted, cleanup is bounded by [releaseCleanupBound], and the result is
  /// [FirmwarePackageStatus.cancelled] with no package: bytes already received
  /// are never reported as verified.
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    final pinned = _requirePinnedCandidate(candidate);
    if (pinned != null) return pinned;

    final watch = _CancellationWatch(cancellation);
    final http.Response response;
    try {
      response = await releaseBoundedGet(
        _client,
        candidate.archiveUrl,
        headers: const {'Accept': 'application/octet-stream'},
        allowedHosts: firmwareReleaseAssetHosts,
        limits: ReleaseResponseLimits(
          maxBytes: math.min(
            _limits.maxArchiveBytes,
            candidate.archiveByteLength,
          ),
          timeout: _limits.requestTimeout,
        ),
        abortTrigger: cancellation,
      );
    } on ReleaseResponseBoundsException catch (error) {
      if (watch.fired) return const FirmwarePackageResult.cancelled();
      if (error.reason == ReleaseResponseBound.timedOut) {
        return FirmwarePackageResult.rejected(
          FirmwarePackageRejection.archiveTimedOut,
          'archive transfer for "${candidate.releaseTag}" did not finish '
          'within ${_limits.requestTimeout.inSeconds} s',
        );
      }
      return FirmwarePackageResult.rejected(
        candidate.archiveByteLength >= _limits.maxArchiveBytes
            ? FirmwarePackageRejection.archiveTooLarge
            : FirmwarePackageRejection.archiveLengthMismatch,
        'archive transfer for "${candidate.releaseTag}" exceeded '
        '${math.min(_limits.maxArchiveBytes, candidate.archiveByteLength)} '
        'bytes',
      );
    } on http.ClientException {
      if (watch.fired) return const FirmwarePackageResult.cancelled();
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.archiveUnavailable,
        'archive request was rejected before a response arrived',
      );
    } on Exception catch (error) {
      if (watch.fired) return const FirmwarePackageResult.cancelled();
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.archiveUnavailable,
        'archive_transfer_failed: ${error.runtimeType}',
      );
    }

    if (watch.fired) return const FirmwarePackageResult.cancelled();
    if (response.statusCode != 200) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.archiveUnavailable,
        'archive request for "${candidate.releaseTag}" failed with '
        'HTTP ${response.statusCode}',
      );
    }
    return verifyArchive(
      candidate: candidate,
      archiveBytes: response.bodyBytes,
    );
  }

  /// Verifies already-transferred [archiveBytes] against [candidate] without
  /// touching the network, so a later slice can also verify staged bytes.
  ///
  /// Checks run in this order, and the first failure names itself: pinned
  /// candidate identity, archive size, archive SHA-256, ZIP structure and
  /// inventory, root manifest, descriptor agreement, image length and digest,
  /// family header.
  FirmwarePackageResult verifyArchive({
    required FirmwareReleaseCandidate candidate,
    required List<int> archiveBytes,
  }) {
    final pinned = _requirePinnedCandidate(candidate);
    if (pinned != null) return pinned;
    try {
      return FirmwarePackageResult.verified(_verify(candidate, archiveBytes));
    } on _PackageRejection catch (rejection) {
      return FirmwarePackageResult.rejected(rejection.reason, rejection.detail);
    }
  }

  FirmwarePackageResult? _requirePinnedCandidate(
    FirmwareReleaseCandidate candidate,
  ) {
    final descriptor = candidate.descriptor;
    final archive = descriptor.archive;
    final expectedUrl = Uri.https(
      'github.com',
      '/${candidate.repository}/releases/download/${descriptor.tag.value}/'
          '${archive.fileName}',
    );
    if (candidate.repository != firmwareReleaseRepository ||
        candidate.releaseTag != descriptor.tag.value ||
        candidate.archiveByteLength != archive.byteLength ||
        candidate.archiveSha256 != archive.sha256 ||
        candidate.archiveUrl != expectedUrl) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.pinnedCandidateMismatch,
        'pinned archive of "${candidate.releaseTag}" is not the archive '
        '${archive.fileName} describes',
      );
    }
    if (candidate.archiveByteLength > _limits.maxArchiveBytes) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.archiveTooLarge,
        'archive of "${candidate.releaseTag}" declares '
        '${candidate.archiveByteLength} bytes, above the '
        '${_limits.maxArchiveBytes}-byte cap',
      );
    }
    return null;
  }

  FirmwareVerifiedPackage _verify(
    FirmwareReleaseCandidate candidate,
    List<int> archiveBytes,
  ) {
    if (archiveBytes.length > _limits.maxArchiveBytes) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveTooLarge,
        'archive is ${archiveBytes.length} bytes, above the '
        '${_limits.maxArchiveBytes}-byte cap',
      );
    }
    if (archiveBytes.length != candidate.archiveByteLength) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveLengthMismatch,
        'archive is ${archiveBytes.length} bytes but "${candidate.releaseTag}" '
        'declares ${candidate.archiveByteLength}',
      );
    }
    final archiveDigest = sha256.convert(archiveBytes).toString();
    if (archiveDigest != candidate.archiveSha256) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveDigestMismatch,
        'archive SHA-256 $archiveDigest does not match the pinned '
        '${candidate.archiveSha256}',
      );
    }

    final bytes = archiveBytes is Uint8List
        ? archiveBytes
        : Uint8List.fromList(archiveBytes);
    final entries = _readInventory(bytes);
    final expectedImagePath = candidate.descriptor.manifest.artifact.imagePath;
    _requireExpectedInventory(entries, expectedImagePath);

    final manifestBytes = _expand(
      entries[firmwarePackageManifestEntryName]!,
      perEntryCap: _limits.maxManifestBytes,
      remainingTotal: _limits.maxTotalUncompressedBytes,
      perEntryReason: FirmwarePackageRejection.manifestTooLarge,
    );
    final manifest = _readManifest(manifestBytes, candidate);

    final imageEntry = entries[expectedImagePath]!;
    final imageBytes = _expand(
      imageEntry,
      perEntryCap: _limits.maxImageBytes,
      remainingTotal: _limits.maxTotalUncompressedBytes - manifestBytes.length,
      perEntryReason: FirmwarePackageRejection.entryTooLarge,
    );

    final artifact = manifest.artifact;
    if (imageBytes.length != artifact.byteLength) {
      throw _PackageRejection(
        FirmwarePackageRejection.imageLengthMismatch,
        'image is ${imageBytes.length} bytes but the manifest declares '
        '${artifact.byteLength}',
      );
    }
    final imageDigest = sha256.convert(imageBytes).toString();
    if (imageDigest != artifact.sha256) {
      throw _PackageRejection(
        FirmwarePackageRejection.imageDigestMismatch,
        'image SHA-256 $imageDigest does not match the manifest '
        '${artifact.sha256}',
      );
    }

    final profile = _headerProfileFor(
      artifact.machineFamily,
      artifact.imageFormat,
    );
    if (profile == null) {
      throw _PackageRejection(
        FirmwarePackageRejection.unsupportedImageFormat,
        'imageFormat "${artifact.imageFormat}" is not supported for family '
        '"${artifact.machineFamily.wireName}" (no registered header profile)',
      );
    }
    try {
      profile.validateImageHeader(Uint8List.fromList(imageBytes));
    } on Object {
      throw _PackageRejection(
        FirmwarePackageRejection.invalidImageHeader,
        'image header of "${artifact.imageFormat}" was rejected by its family '
        'profile',
      );
    }

    return FirmwareVerifiedPackage._(
      candidate: candidate,
      manifest: manifest,
      imageBytes: imageBytes,
      archiveByteLength: candidate.archiveByteLength,
      archiveSha256: candidate.archiveSha256,
    );
  }

  /// Requires the archive to hold exactly the root manifest and the image the
  /// pinned descriptor names, before any entry is expanded.
  ///
  /// The descriptor is the pinned expectation here, so an archive whose
  /// inventory differs from it is refused without inflating a single entry,
  /// including the root manifest itself.
  void _requireExpectedInventory(
    Map<String, _ArchiveEntry> entries,
    String imagePath,
  ) {
    final unexpected = entries.keys.where(
      (name) => name != firmwarePackageManifestEntryName && name != imagePath,
    );
    if (entries.length != 2 || unexpected.isNotEmpty) {
      throw _PackageRejection(
        FirmwarePackageRejection.unexpectedArchiveInventory,
        'archive must contain exactly "$firmwarePackageManifestEntryName" and '
        '"$imagePath", found ${entries.length} '
        '${entries.length == 1 ? 'entry' : 'entries'}',
      );
    }
  }

  FirmwareReleaseManifest _readManifest(
    Uint8List manifestBytes,
    FirmwareReleaseCandidate candidate,
  ) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(manifestBytes));
    } on FormatException {
      throw const _PackageRejection(
        FirmwarePackageRejection.manifestRejected,
        'root manifest is not UTF-8 JSON',
      );
    }
    _requireDepth(decoded);
    if (decoded is! Map<String, Object?>) {
      throw const _PackageRejection(
        FirmwarePackageRejection.manifestRejected,
        'root manifest is not a JSON object',
      );
    }
    final FirmwareReleaseManifest manifest;
    try {
      manifest = FirmwareReleaseManifest.fromJson(
        decoded,
        imageFormatProfiles: _imageFormatProfiles,
      );
    } on FirmwareReleaseFormatException catch (error) {
      throw _PackageRejection(
        FirmwarePackageRejection.manifestRejected,
        'root manifest rejected: ${error.reason.code}',
      );
    }
    try {
      manifest.verifyEquals(candidate.descriptor.manifest);
    } on FirmwareReleaseFormatException {
      throw const _PackageRejection(
        FirmwarePackageRejection.manifestMismatch,
        'archive manifest does not match the pinned descriptor',
      );
    }
    return manifest;
  }

  void _requireDepth(Object? root) {
    final stack = <(Object?, int)>[(root, 1)];
    while (stack.isNotEmpty) {
      final (node, depth) = stack.removeLast();
      final children = node is Map
          ? node.values
          : node is List
          ? node
          : null;
      if (children == null) continue;
      if (depth > _limits.maxManifestDepth) {
        throw _PackageRejection(
          FirmwarePackageRejection.manifestTooDeep,
          'root manifest nests deeper than ${_limits.maxManifestDepth} '
          'containers',
        );
      }
      for (final child in children) {
        stack.add((child, depth + 1));
      }
    }
  }

  FirmwareImageHeaderProfile? _headerProfileFor(
    FirmwareReleaseFamily family,
    String imageFormat,
  ) {
    for (final profile in _imageHeaderProfiles) {
      if (profile.family == family && profile.imageFormat == imageFormat) {
        return profile;
      }
    }
    return null;
  }

  /// Reads the complete entry inventory without expanding it, exclusively from
  /// the ordinary central directory [_readStructure] proved.
  ///
  /// No archive library parser is used: this walk is the only interpretation of
  /// the archive, so nothing can recover a different directory or treat metadata
  /// bytes as ZIP64 framing. Every entry is required to be a regular file named
  /// unambiguously, stored or deflated, unencrypted, with framed non-ZIP64 extra
  /// fields, a local header that agrees with the central directory on name,
  /// flags, method, CRC and sizes, and local spans that tile the region before
  /// the directory.
  Map<String, _ArchiveEntry> _readInventory(Uint8List bytes) {
    final structure = _readStructure(bytes);
    final entries = <String, _ArchiveEntry>{};
    for (final header in _readDirectory(bytes, structure)) {
      final kind = _entryKind(header);
      final rawName = header.name;
      final name = kind == _EntryKind.directory
          ? rawName.substring(0, rawName.length - 1)
          : rawName;
      _requireEntryName(name);
      if (entries.containsKey(name)) {
        throw _PackageRejection(
          FirmwarePackageRejection.duplicateEntryName,
          'archive holds "$name" more than once',
        );
      }
      if (kind != _EntryKind.file) {
        throw _PackageRejection(
          FirmwarePackageRejection.unsupportedEntryKind,
          'archive entry "$name" is a ${kind.name}',
        );
      }
      if ((header.flags & 0x1) != 0) {
        throw _PackageRejection(
          FirmwarePackageRejection.encryptedEntry,
          'archive entry "$name" is encrypted',
        );
      }
      final unsupportedFlags = header.flags & ~0x0006;
      if (unsupportedFlags != 0) {
        throw _PackageRejection(
          FirmwarePackageRejection.unsupportedEntryFlags,
          'archive entry "$name" sets unsupported general purpose flags '
          '0x${unsupportedFlags.toRadixString(16)}',
        );
      }
      if (header.compressionMethod != ZipFile.zipCompressionStore &&
          header.compressionMethod != ZipFile.zipCompressionDeflate) {
        throw _PackageRejection(
          FirmwarePackageRejection.unsupportedEntryCompression,
          'archive entry "$name" uses compression method '
          '${header.compressionMethod}',
        );
      }
      entries[name] = _readEntry(bytes, header, structure, name);
    }
    _requireTiledLayout(entries.values, structure.directoryOffset);
    if (entries.isEmpty ||
        !entries.containsKey(firmwarePackageManifestEntryName)) {
      throw _PackageRejection(
        FirmwarePackageRejection.unexpectedArchiveInventory,
        'archive has no root "$firmwarePackageManifestEntryName" entry',
      );
    }
    return entries;
  }

  /// Reads every central directory entry out of the interval between the
  /// directory offset and the end record, in the order the archive stores them.
  ///
  /// The interval is walked exactly once, over its proved bounds, and the
  /// entries have to account for all of its bytes, so no framing this acquirer
  /// does not model can hide inside it.
  List<_CentralEntry> _readDirectory(
    Uint8List bytes,
    _ArchiveStructure structure,
  ) {
    if (structure.directorySize > _limits.maxParseBytes) {
      throw const _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'central directory parse read past the configured parse budget',
      );
    }
    final end = structure.directoryOffset + structure.directorySize;
    final entries = <_CentralEntry>[];
    var cursor = structure.directoryOffset;
    for (var index = 0; index < structure.entryCount; index++) {
      if (cursor + _centralHeaderSize > end ||
          _uint32(bytes, cursor) != _centralHeaderSignature) {
        throw const _PackageRejection(
          FirmwarePackageRejection.archiveNotSupported,
          'archive central directory entry is malformed',
        );
      }
      final nameLength = _uint16(bytes, cursor + 28);
      final extraLength = _uint16(bytes, cursor + 30);
      final commentLength = _uint16(bytes, cursor + 32);
      final extraStart = cursor + _centralHeaderSize + nameLength;
      final next = extraStart + extraLength + commentLength;
      if (next > end) {
        throw const _PackageRejection(
          FirmwarePackageRejection.archiveNotSupported,
          'archive central directory entry overruns the directory',
        );
      }
      if (commentLength != 0) {
        throw const _PackageRejection(
          FirmwarePackageRejection.archiveNotSupported,
          'archive central directory entry carries a comment, which a firmware '
          'package does not',
        );
      }
      if (_uint16(bytes, cursor + 34) != 0 ||
          _uint32(bytes, cursor + 20) == _zip64Sentinel ||
          _uint32(bytes, cursor + 24) == _zip64Sentinel ||
          _uint32(bytes, cursor + 42) == _zip64Sentinel) {
        throw const _PackageRejection(
          FirmwarePackageRejection.archiveNotSupported,
          'archive central directory uses multi-disk or ZIP64 fields',
        );
      }
      _requireExtraFields(bytes, extraStart, extraLength, 'central directory');
      entries.add(
        _CentralEntry(
          name: latin1.decode(
            bytes.sublist(cursor + _centralHeaderSize, extraStart),
          ),
          versionMadeBy: _uint16(bytes, cursor + 4),
          flags: _uint16(bytes, cursor + 8),
          compressionMethod: _uint16(bytes, cursor + 10),
          crc32: _uint32(bytes, cursor + 16),
          compressedSize: _uint32(bytes, cursor + 20),
          uncompressedSize: _uint32(bytes, cursor + 24),
          externalFileAttributes: _uint32(bytes, cursor + 38),
          localHeaderOffset: _uint32(bytes, cursor + 42),
        ),
      );
      cursor = next;
    }
    if (cursor != end) {
      throw const _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive central directory holds bytes outside its entries',
      );
    }
    return entries;
  }

  _ArchiveEntry _readEntry(
    Uint8List bytes,
    _CentralEntry header,
    _ArchiveStructure structure,
    String name,
  ) {
    final start = header.localHeaderOffset;
    if (start < 0 || start + 30 > structure.directoryOffset) {
      throw _PackageRejection(
        FirmwarePackageRejection.entryMetadataMismatch,
        'archive entry "$name" has a local header outside the archive',
      );
    }
    if (_uint32(bytes, start) != _localHeaderSignature) {
      throw _PackageRejection(
        FirmwarePackageRejection.entryMetadataMismatch,
        'archive entry "$name" has no local header signature',
      );
    }
    final localFlags = _uint16(bytes, start + 6);
    final localMethod = _uint16(bytes, start + 8);
    final localCrc = _uint32(bytes, start + 14);
    final localCompressedSize = _uint32(bytes, start + 18);
    final localUncompressedSize = _uint32(bytes, start + 22);
    final nameLength = _uint16(bytes, start + 26);
    final extraLength = _uint16(bytes, start + 28);
    final extraStart = start + 30 + nameLength;
    final payloadStart = extraStart + extraLength;
    if (payloadStart > structure.directoryOffset || payloadStart < start + 30) {
      throw _PackageRejection(
        FirmwarePackageRejection.entryMetadataMismatch,
        'archive entry "$name" local header overruns the archive',
      );
    }
    if (localCompressedSize == _zip64Sentinel ||
        localUncompressedSize == _zip64Sentinel) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive entry "$name" local header uses ZIP64 fields, which a '
        'firmware package does not',
      );
    }
    _requireExtraFields(
      bytes,
      extraStart,
      extraLength,
      'entry "$name" local header',
    );
    final payloadEnd = payloadStart + header.compressedSize;
    final localName = ListEquality<int>().equals(
      bytes.sublist(start + 30, start + 30 + nameLength),
      utf8.encode(name),
    );
    if (!localName ||
        localFlags != header.flags ||
        localMethod != header.compressionMethod ||
        localCrc != header.crc32 ||
        localCompressedSize != header.compressedSize ||
        localUncompressedSize != header.uncompressedSize) {
      throw _PackageRejection(
        FirmwarePackageRejection.entryMetadataMismatch,
        'archive entry "$name" disagrees with its local header',
      );
    }
    if (payloadEnd > structure.directoryOffset ||
        payloadEnd > bytes.length ||
        payloadEnd < payloadStart) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive entry "$name" payload does not fit the archive',
      );
    }
    return _ArchiveEntry(
      name: name,
      compression: header.compressionMethod,
      crc32: header.crc32,
      uncompressedSize: header.uncompressedSize,
      headerOffset: start,
      payload: Uint8List.sublistView(bytes, payloadStart, payloadEnd),
      payloadEnd: payloadEnd,
    );
  }

  /// Requires the local headers and payloads to tile the whole region before the
  /// central directory, in ascending order and without overlap.
  ///
  /// A gap in front of an entry, or two entries claiming the same bytes, leaves
  /// room for framing this acquirer does not model, including a second end
  /// record, so the actual layout has to be the one the supported form declares
  /// rather than something merely consistent with the central directory.
  void _requireTiledLayout(
    Iterable<_ArchiveEntry> entries,
    int directoryOffset,
  ) {
    final ordered = entries.toList()
      ..sort((a, b) => a.headerOffset.compareTo(b.headerOffset));
    var cursor = 0;
    for (final entry in ordered) {
      if (entry.headerOffset < cursor) {
        throw _PackageRejection(
          FirmwarePackageRejection.archiveNotSupported,
          'archive entry "${entry.name}" starts inside the local header or '
          'payload of an earlier entry',
        );
      }
      if (entry.headerOffset > cursor) {
        throw _PackageRejection(
          FirmwarePackageRejection.archiveNotSupported,
          cursor == 0
              ? 'archive holds ${entry.headerOffset} unaccounted bytes before '
                    'its first local header'
              : 'archive holds ${entry.headerOffset - cursor} unaccounted bytes '
                    'before the local header of "${entry.name}"',
        );
      }
      cursor = entry.payloadEnd;
    }
    if (cursor != directoryOffset) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive holds ${directoryOffset - cursor} unaccounted bytes between '
        'its last entry and the central directory',
      );
    }
  }

  Uint8List _expand(
    _ArchiveEntry entry, {
    required int perEntryCap,
    required int remainingTotal,
    required FirmwarePackageRejection perEntryReason,
  }) {
    final cap = math.min(perEntryCap, remainingTotal);
    final output = _BoundedArchiveOutput(
      cap,
      remainingTotal < perEntryCap
          ? FirmwarePackageRejection.totalUncompressedTooLarge
          : perEntryReason,
    );
    if (entry.compression == ZipFile.zipCompressionStore) {
      output.add(entry.payload);
    } else {
      _inflateInto(entry, output);
    }
    final bytes = output.takeBytes();
    if (bytes.length != entry.uncompressedSize) {
      throw _PackageRejection(
        FirmwarePackageRejection.entryMetadataMismatch,
        'archive entry "${entry.name}" emitted ${bytes.length} bytes but '
        'declares ${entry.uncompressedSize}',
      );
    }
    if (getCrc32(bytes) != entry.crc32) {
      throw _PackageRejection(
        FirmwarePackageRejection.crcMismatch,
        'archive entry "${entry.name}" CRC-32 does not match its content',
      );
    }
    return bytes;
  }

  /// Inflates [entry] straight into [output] one bounded compressed chunk at a
  /// time.
  ///
  /// The decoder writes what it produces into the sink as it goes, so a cap
  /// violation aborts the conversion and stops the rest of the payload from ever
  /// being handed over, instead of expanding everything and judging the result
  /// afterwards.
  void _inflateInto(_ArchiveEntry entry, _BoundedArchiveOutput output) {
    final conversion = ZLibCodec(raw: true).decoder
        .startChunkedConversion(output);
    var offset = 0;
    try {
      while (offset < entry.payload.length) {
        final end = math.min(offset + _inflateChunkBytes, entry.payload.length);
        conversion.add(Uint8List.sublistView(entry.payload, offset, end));
        offset = end;
      }
      conversion.close();
    } on _PackageRejection {
      rethrow;
    } on Object catch (error) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive entry "${entry.name}" is not a readable deflate stream: '
        '${error.runtimeType}',
      );
    }
  }

  /// Bounds the ZIP framing and returns the one ordinary directory it proves.
  ///
  /// The archive must end with one comment-free end record, describe one disk
  /// and one complete directory, and hold a central directory that ends exactly
  /// at that end record. Because the entry spans are also required to tile the
  /// region before the directory, no byte of the archive is left for a second
  /// end record or any other framing this acquirer does not model, so the end
  /// record at the end of the file is the only one a reader could take for the
  /// archive's own. Payload and metadata bytes that happen to spell a record
  /// signature are content, not framing, and are never scanned for signatures.
  _ArchiveStructure _readStructure(Uint8List bytes) {
    const endSize = 22;
    if (bytes.length < endSize) {
      throw const _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive is too short to hold a ZIP end-of-central-directory record',
      );
    }
    final endOffset = bytes.length - endSize;
    if (_uint32(bytes, endOffset) != _endOfCentralDirectorySignature) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        _isZip64Layout(bytes, endOffset)
            ? 'archive uses ZIP64 end-of-central-directory framing, which a '
                  'firmware package does not'
            : 'archive does not end with a ZIP end-of-central-directory record',
      );
    }
    if (_uint16(bytes, endOffset + 20) != 0) {
      throw const _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive end record carries a comment, which a firmware package does '
        'not',
      );
    }
    if (_uint16(bytes, endOffset + 4) != 0 ||
        _uint16(bytes, endOffset + 6) != 0) {
      throw const _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive is split across disks',
      );
    }
    final entriesOnDisk = _uint16(bytes, endOffset + 8);
    final entryCount = _uint16(bytes, endOffset + 10);
    final directorySize = _uint32(bytes, endOffset + 12);
    final directoryOffset = _uint32(bytes, endOffset + 16);
    if (entryCount == 0 || entryCount != entriesOnDisk) {
      throw const _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive end record does not describe a single complete directory',
      );
    }
    if (entryCount > _limits.maxEntries) {
      throw _PackageRejection(
        FirmwarePackageRejection.tooManyEntries,
        'archive declares $entryCount entries, above the '
        '${_limits.maxEntries}-entry cap',
      );
    }
    if (directoryOffset + directorySize != endOffset) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        _isZip64Layout(bytes, endOffset)
            ? 'archive uses ZIP64 end-of-central-directory framing, which a '
                  'firmware package does not'
            : 'archive central directory does not end at the ZIP end record',
      );
    }
    return _ArchiveStructure(
      entryCount: entryCount,
      directoryOffset: directoryOffset,
      directorySize: directorySize,
    );
  }
}

void _requireEntryName(String name) {
  if (name.isEmpty) {
    throw const _PackageRejection(
      FirmwarePackageRejection.invalidEntryName,
      'archive holds an entry with an empty name',
    );
  }
  if (name.startsWith('/') || name.contains(r'\')) {
    throw const _PackageRejection(
      FirmwarePackageRejection.invalidEntryName,
      'archive entry name is not a relative "/"-separated path',
    );
  }
  for (final unit in name.codeUnits) {
    if (unit < 0x20 || unit > 0x7e) {
      throw const _PackageRejection(
        FirmwarePackageRejection.invalidEntryName,
        'archive entry name holds a non-printable code point',
      );
    }
  }
  for (final segment in name.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw const _PackageRejection(
        FirmwarePackageRejection.invalidEntryName,
        'archive entry name has an unsafe path segment',
      );
    }
  }
}

enum _EntryKind { file, directory, link, other }

/// Entry kind from the local file name and, for Unix-made archives, the mode
/// in the external attributes. Anything that is not a regular file or a
/// directory is rejected by the caller.
_EntryKind _entryKind(_CentralEntry header) {
  final directoryByName = header.name.endsWith('/');
  final kindFromName = directoryByName ? _EntryKind.directory : _EntryKind.file;
  if (header.versionMadeBy >> 8 != 3) return kindFromName;
  final fileType = (header.externalFileAttributes >> 16) & 0xf000;
  return switch (fileType) {
    0x0000 => kindFromName,
    0x4000 => directoryByName ? _EntryKind.directory : _EntryKind.other,
    0x8000 => directoryByName ? _EntryKind.other : _EntryKind.file,
    0xa000 => _EntryKind.link,
    _ => _EntryKind.other,
  };
}

/// Requires [length] bytes of extra fields to be framed as header-id and size
/// pairs that end exactly at their declared length, with no ZIP64 field among
/// them. The same rule applies to a local header and to a central directory
/// entry, so metadata framing cannot differ between the two interpretations of
/// one entry.
void _requireExtraFields(Uint8List bytes, int start, int length, String where) {
  var cursor = start;
  final end = start + length;
  while (cursor < end) {
    if (cursor + 4 > end) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive $where extra fields are not framed as header-id and size '
        'pairs',
      );
    }
    final id = _uint16(bytes, cursor);
    final size = _uint16(bytes, cursor + 2);
    if (id == _zip64ExtraFieldId) {
      throw _PackageRejection(
        FirmwarePackageRejection.archiveNotSupported,
        'archive $where uses a ZIP64 extra field, which a firmware package does '
        'not',
      );
    }
    cursor += 4 + size;
  }
  if (cursor != end) {
    throw _PackageRejection(
      FirmwarePackageRejection.archiveNotSupported,
      'archive $where extra field overruns its bytes',
    );
  }
}

const int _endOfCentralDirectorySignature = 0x06054b50;
const int _centralHeaderSignature = 0x02014b50;
const int _centralHeaderSize = 46;
const int _localHeaderSignature = 0x04034b50;
const int _zip64LocatorSignature = 0x07064b50;
const int _zip64Sentinel = 0xffffffff;
const int _zip64ExtraFieldId = 0x0001;
const int _zip64LocatorSize = 20;
const int _inflateChunkBytes = 1024;
const int _maxDetailLength = 200;

int _uint16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _uint32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

bool _isZip64Layout(Uint8List bytes, int endOffset) {
  final locatorOffset = endOffset - _zip64LocatorSize;
  if (locatorOffset < 0) return false;
  return _uint32(bytes, locatorOffset) == _zip64LocatorSignature;
}

/// Output of a bounded expansion: it refuses the chunk that would take the
/// emitted total past its cap while the payload is still being produced, so a
/// declared size never decides how much is inflated and a small payload cannot
/// expand beyond the cap before it is rejected.
final class _BoundedArchiveOutput implements Sink<List<int>> {
  _BoundedArchiveOutput(this.maxBytes, this.overflowReason);

  final int maxBytes;
  final FirmwarePackageRejection overflowReason;
  final _bytes = BytesBuilder();

  @override
  void add(List<int> bytes) {
    final room = maxBytes - _bytes.length;
    if (bytes.length > room) {
      if (room > 0) _bytes.add(bytes.sublist(0, room));
      throw _PackageRejection(
        overflowReason,
        'archive entry emitted more than $maxBytes bytes',
      );
    }
    _bytes.add(bytes);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _bytes.takeBytes();
}

final class _ArchiveStructure {
  const _ArchiveStructure({
    required this.entryCount,
    required this.directoryOffset,
    required this.directorySize,
  });

  final int entryCount;
  final int directoryOffset;
  final int directorySize;
}

/// One central directory entry, read only from the interval the archive
/// structure proved.
final class _CentralEntry {
  const _CentralEntry({
    required this.name,
    required this.versionMadeBy,
    required this.flags,
    required this.compressionMethod,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.externalFileAttributes,
    required this.localHeaderOffset,
  });

  final String name;
  final int versionMadeBy;
  final int flags;
  final int compressionMethod;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int externalFileAttributes;
  final int localHeaderOffset;
}

final class _ArchiveEntry {
  const _ArchiveEntry({
    required this.name,
    required this.compression,
    required this.crc32,
    required this.uncompressedSize,
    required this.headerOffset,
    required this.payload,
    required this.payloadEnd,
  });

  final String name;
  final int compression;
  final int crc32;
  final int uncompressedSize;
  final int headerOffset;
  final Uint8List payload;
  final int payloadEnd;
}

/// An unverifiable package, thrown internally and reported as a rejected
/// result at the boundary.
final class _PackageRejection implements Exception {
  const _PackageRejection(this.reason, this.detail);

  final FirmwarePackageRejection reason;
  final String detail;
}

/// Records whether the caller's cancellation has completed, so an aborted
/// transfer can be reported as cancelled rather than as a transport timeout.
final class _CancellationWatch {
  _CancellationWatch(Future<void>? trigger) {
    trigger?.then<void>(
      (_) => _fired = true,
      onError: (Object _) => _fired = true,
    );
  }

  bool _fired = false;

  bool get fired => _fired;
}
