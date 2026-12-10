// ignore_for_file: prefer_initializing_formals

/// Host-side release source for published Bengle firmware.
///
/// It answers for the two Bengle streams, stable and nightly, of the official
/// anonymous provider over [firmwareReleaseRepository]. Each check selects the
/// newest release of the requested stream from the published listing; nothing
/// is pinned by this build, so a newly published release is selected by the
/// next check on the same instance and no rebuild is needed per release.
///
/// Acquisition accepts only the candidate this instance returned for that
/// stream, so a caller-supplied or stale candidate never reaches the network.
/// It then re-checks everything a host can prove without the producer's keys:
/// the public header, the 1 KiB block geometry, the 4 KiB header and checksum
/// region, the per-block and image-wide checksums as stored, the exact image
/// length those fields require, and agreement between the manifest and those
/// bytes. It does not decrypt the payload and therefore checks no
/// decrypted-payload checksum, and it makes no claim about a variant that the
/// release manifest does not state: a factory or bootloader image is refused by
/// the shared manifest model, never by classifying these bytes.
library;

import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:reaprime/src/services/firmware/de1_firmware_header.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// The image format this release source accepts. A manifest stating any other
/// format has no profile here and is refused rather than reinterpreted.
const String bengleFirmwareImageFormat = 'bengle';

/// The complete header vocabulary a Bengle manifest must state, and the only
/// vocabulary it may state.
const Set<String> bengleFirmwareHeaderKeys = {
  'expectedHeaderBoardMarker',
  'expectedBodyByteCount',
  'expectedCpuByteCount',
  'expectedBleByteCount',
};

const int bengleFirmwareBoardMarker = 0xBE100001;
const int bengleFirmwareCompressedBoardMarker = 0xBE1C0001;
const String bengleMs24BootloaderRestrictionCode = 'bengle_ms24_bootloader';
const String bengleMs24BootloaderUnverifiedWarning =
    'bengle_ms24_bootloader_unverified';
const int bengleFirmwareMaxDecodedByteCount = 6 * 1024 * 1024;

/// Hard wall on the declared body byte count.
const int bengleFirmwareMaxBodyByteCount =
    De1FirmwareHeader.maxBengleFirmwareImageByteLength -
    bengleFirmwareHeaderRegionByteCount;

/// Hard wall on the declared CPU segment byte count.
const int bengleFirmwareMaxCpuByteCount = 1024 * (512 - 128);

/// Alignment the format requires of each declared segment.
const int bengleFirmwareSegmentAlignment = 32;

/// Payload block size the per-block checksums are computed over.
const int bengleFirmwareBlockByteCount = 1024;

/// Entries in the fixed checksum table that follows the header.
const int bengleFirmwareChecksumTableEntries = 1008;

/// Bytes of the public header that precedes the checksum table.
const int bengleFirmwareHeaderByteCount = 64;

/// Bytes of the header and checksum region that precedes the payload.
const int bengleFirmwareHeaderRegionByteCount =
    bengleFirmwareHeaderByteCount + bengleFirmwareChecksumTableEntries * 4;

/// The only image bytes this source may show or carry forward.
///
/// [verify] interprets the public header of one image and proves the geometry,
/// the length and the checksums the stored bytes carry. It does not decrypt
/// anything and does not claim which variant produced the bytes.
final class BengleFirmwareImageHeader {
  const BengleFirmwareImageHeader._({
    required this.checkSum,
    required this.boardMarker,
    required this.version,
    required this.bodyByteCount,
    required this.cpuByteCount,
    required this.bleByteCount,
    required this.headerSum,
  });

  /// Checksum over the checksum table and the payload as stored.
  final int checkSum;

  /// The board marker word, accepted only as [bengleFirmwareBoardMarker] or
  /// [bengleFirmwareCompressedBoardMarker].
  final int boardMarker;

  /// The monotonic numeric version the producer stamped.
  final int version;

  /// Declared payload bytes after the header and checksum region.
  final int bodyByteCount;

  /// Decoded CPU segment bytes, at the start of the decoded payload.
  final int cpuByteCount;

  /// Decoded BLE segment bytes, immediately after the CPU segment.
  final int bleByteCount;

  /// Checksum over the header fields that precede it.
  final int headerSum;

  bool get isCompressed => boardMarker == bengleFirmwareCompressedBoardMarker;

  /// Whether the stored bytes fill this header's declared block grid.
  int get imageByteCount => _imageByteCountForBody(bodyByteCount);

  /// Proves [image] is one complete, self-consistent image of this format,
  /// throwing [FirmwareImageHeaderRejected] naming the first check that failed.
  static BengleFirmwareImageHeader verify(Uint8List image) {
    if (image.length < bengleFirmwareHeaderRegionByteCount) {
      throw const FirmwareImageHeaderRejected(
        'image is shorter than its 4 KiB header and checksum region',
      );
    }
    final view = ByteData.sublistView(image);
    int field(int offset) => view.getUint32(offset, Endian.little);

    final checkSum = field(0);
    final boardMarker = field(4);
    final version = field(8);
    final bodyByteCount = field(12);
    final cpuByteCount = field(16);
    final bleByteCount = field(20);
    final headerSum = field(60);

    if (boardMarker != bengleFirmwareBoardMarker &&
        boardMarker != bengleFirmwareCompressedBoardMarker) {
      throw FirmwareImageHeaderRejected(
        'board marker 0x${boardMarker.toRadixString(16).padLeft(8, '0')} is '
        'neither the raw nor the compressed application marker',
      );
    }
    final compressed = boardMarker == bengleFirmwareCompressedBoardMarker;
    if (bodyByteCount <= 0 || bodyByteCount > bengleFirmwareMaxBodyByteCount) {
      throw FirmwareImageHeaderRejected(
        'body byte count $bodyByteCount is outside 1..'
        '$bengleFirmwareMaxBodyByteCount',
      );
    }
    if (cpuByteCount <= 0 ||
        cpuByteCount > bengleFirmwareMaxCpuByteCount ||
        cpuByteCount % bengleFirmwareSegmentAlignment != 0) {
      throw FirmwareImageHeaderRejected(
        'cpu byte count $cpuByteCount is not an aligned segment within '
        '$bengleFirmwareMaxCpuByteCount bytes',
      );
    }
    if (bleByteCount <= 0 ||
        bleByteCount % bengleFirmwareSegmentAlignment != 0) {
      throw FirmwareImageHeaderRejected(
        'ble byte count $bleByteCount is not an aligned non-empty segment',
      );
    }
    if (compressed) {
      if (cpuByteCount + bleByteCount > bengleFirmwareMaxDecodedByteCount) {
        throw FirmwareImageHeaderRejected(
          'decoded segments of $cpuByteCount and $bleByteCount bytes exceed the '
          '$bengleFirmwareMaxDecodedByteCount byte inflated payload ceiling',
        );
      }
    } else if (cpuByteCount > bodyByteCount ||
        cpuByteCount + bleByteCount > bodyByteCount) {
      throw FirmwareImageHeaderRejected(
        'cpu and ble byte counts $cpuByteCount and $bleByteCount are not '
        'segments inside the $bodyByteCount byte body',
      );
    }
    if (version <= 0) {
      throw FirmwareImageHeaderRejected(
        'version $version is not a positive build number',
      );
    }

    final blockCount =
        (bodyByteCount + bengleFirmwareBlockByteCount - 1) ~/
        bengleFirmwareBlockByteCount;
    final expectedByteCount =
        bengleFirmwareHeaderRegionByteCount +
        blockCount * bengleFirmwareBlockByteCount;
    if (image.length != expectedByteCount) {
      throw FirmwareImageHeaderRejected(
        'image is ${image.length} bytes but its declared body needs '
        '$expectedByteCount',
      );
    }
    if (_checksumOf(image, 0, bengleFirmwareHeaderByteCount - 4) != headerSum) {
      throw const FirmwareImageHeaderRejected(
        'header checksum does not match the header fields',
      );
    }

    for (var block = 0; block < blockCount; block++) {
      final stored = field(bengleFirmwareHeaderByteCount + block * 4);
      final payloadStart =
          bengleFirmwareHeaderRegionByteCount +
          block * bengleFirmwareBlockByteCount;
      final computed = _checksumOf(
        image,
        payloadStart,
        payloadStart + bengleFirmwareBlockByteCount,
      );
      if (stored != computed) {
        throw FirmwareImageHeaderRejected(
          'block checksum $block does not match its payload block',
        );
      }
    }
    for (
      var entry = blockCount;
      entry < bengleFirmwareChecksumTableEntries;
      entry++
    ) {
      if (field(bengleFirmwareHeaderByteCount + entry * 4) != 0) {
        throw FirmwareImageHeaderRejected(
          'unused checksum entry $entry is not zero',
        );
      }
    }
    if (_checksumOf(image, bengleFirmwareHeaderByteCount, image.length) !=
        checkSum) {
      throw const FirmwareImageHeaderRejected(
        'image checksum does not match its checksum table and payload',
      );
    }

    return BengleFirmwareImageHeader._(
      checkSum: checkSum,
      boardMarker: boardMarker,
      version: version,
      bodyByteCount: bodyByteCount,
      cpuByteCount: cpuByteCount,
      bleByteCount: bleByteCount,
      headerSum: headerSum,
    );
  }
}

int _imageByteCountForBody(int bodyByteCount) =>
    bengleFirmwareHeaderRegionByteCount +
    ((bodyByteCount + bengleFirmwareBlockByteCount - 1) ~/
            bengleFirmwareBlockByteCount) *
        bengleFirmwareBlockByteCount;

int _checksumOf(Uint8List bytes, int start, int end) {
  var chk1 = 0;
  var chk2 = 0;
  for (var index = start; index < end; index++) {
    chk1 = (chk1 + bytes[index] + 1) & 0xFFFF;
    chk2 = (chk2 + chk1) & 0xFFFF;
  }
  return (chk1 << 16) | chk2;
}

final RegExp _sha7Pattern = RegExp(r'^[0-9a-f]{7}$');

const Set<String> _readbackKeys = {'sha7', 'dirty'};

/// The header expectations one Bengle manifest states, validated once.
final class _HeaderExpectation {
  const _HeaderExpectation({
    required this.boardMarker,
    required this.bodyByteCount,
    required this.cpuByteCount,
    required this.bleByteCount,
  });

  final int boardMarker;
  final int bodyByteCount;
  final int cpuByteCount;
  final int bleByteCount;

  bool get isCompressed => boardMarker == bengleFirmwareCompressedBoardMarker;

  int get imageByteCount => _imageByteCountForBody(bodyByteCount);

  static _HeaderExpectation parse(Map<String, Object?> header) {
    for (final key in header.keys) {
      if (!bengleFirmwareHeaderKeys.contains(key)) {
        _rejectHeader('unexpected field "$key"');
      }
    }
    for (final key in bengleFirmwareHeaderKeys) {
      if (!header.containsKey(key)) {
        _rejectHeader('missing field "$key"');
      }
    }
    final boardMarker = header['expectedHeaderBoardMarker'];
    if (boardMarker is! int ||
        (boardMarker != bengleFirmwareBoardMarker &&
            boardMarker != bengleFirmwareCompressedBoardMarker)) {
      _rejectHeader(
        'expectedHeaderBoardMarker must be $bengleFirmwareBoardMarker or '
        '$bengleFirmwareCompressedBoardMarker',
      );
    }
    final bodyByteCount = header['expectedBodyByteCount'];
    if (bodyByteCount is! int ||
        bodyByteCount <= 0 ||
        bodyByteCount > bengleFirmwareMaxBodyByteCount) {
      _rejectHeader(
        'expectedBodyByteCount must be between 1 and '
        '$bengleFirmwareMaxBodyByteCount',
      );
    }
    final cpuByteCount = header['expectedCpuByteCount'];
    if (cpuByteCount is! int ||
        cpuByteCount <= 0 ||
        cpuByteCount > bengleFirmwareMaxCpuByteCount ||
        cpuByteCount % bengleFirmwareSegmentAlignment != 0) {
      _rejectHeader(
        'expectedCpuByteCount must be an aligned segment within '
        '$bengleFirmwareMaxCpuByteCount bytes',
      );
    }
    final bleByteCount = header['expectedBleByteCount'];
    if (bleByteCount is! int ||
        bleByteCount <= 0 ||
        bleByteCount % bengleFirmwareSegmentAlignment != 0) {
      _rejectHeader(
        'expectedBleByteCount must be an aligned non-empty segment',
      );
    }
    if (boardMarker == bengleFirmwareCompressedBoardMarker) {
      if (cpuByteCount + bleByteCount > bengleFirmwareMaxDecodedByteCount) {
        _rejectHeader(
          'the expected decoded CPU and BLE segments must fit inside the '
          '$bengleFirmwareMaxDecodedByteCount byte inflated payload ceiling',
        );
      }
    } else if (cpuByteCount > bodyByteCount ||
        cpuByteCount + bleByteCount > bodyByteCount) {
      _rejectHeader(
        'the expected CPU and BLE segments must fit inside the expected body '
        'byte count',
      );
    }
    return _HeaderExpectation(
      boardMarker: boardMarker,
      bodyByteCount: bodyByteCount,
      cpuByteCount: cpuByteCount,
      bleByteCount: bleByteCount,
    );
  }

  void require(BengleFirmwareImageHeader header) {
    if (header.boardMarker != boardMarker) {
      throw FirmwareImageHeaderRejected(
        'image board marker 0x'
        '${header.boardMarker.toRadixString(16).padLeft(8, '0')} is not the '
        'declared one',
      );
    }
    if (header.bodyByteCount != bodyByteCount) {
      throw FirmwareImageHeaderRejected(
        'image body is ${header.bodyByteCount} bytes but the manifest declares '
        '$bodyByteCount',
      );
    }
    if (header.cpuByteCount != cpuByteCount) {
      throw FirmwareImageHeaderRejected(
        'image CPU segment is ${header.cpuByteCount} bytes but the manifest '
        'declares $cpuByteCount',
      );
    }
    if (header.bleByteCount != bleByteCount) {
      throw FirmwareImageHeaderRejected(
        'image BLE segment is ${header.bleByteCount} bytes but the manifest '
        'declares $bleByteCount',
      );
    }
  }
}

Never _rejectHeader(String message) => throw FirmwareReleaseFormatException(
  FirmwareReleaseRejection.invalidHeaderExpectation,
  message,
);

Never _rejectReadback(String message) => throw FirmwareReleaseFormatException(
  FirmwareReleaseRejection.invalidSourceReadback,
  message,
);

bool bengleArtifactRequiresMs24(FirmwareReleaseArtifact artifact) =>
    artifact.header['expectedHeaderBoardMarker'] ==
    bengleFirmwareCompressedBoardMarker;

/// The metadata contract of one Bengle release.
final class BengleFirmwareImageFormatProfile
    implements FirmwareImageFormatProfile {
  const BengleFirmwareImageFormatProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.bengle;

  @override
  String get imageFormat => bengleFirmwareImageFormat;

  @override
  void validateHeaderExpectation(Map<String, Object?> header) =>
      _HeaderExpectation.parse(header);

  @override
  void validateSourceReadback(
    Map<String, Object?>? readback, {
    required String commit,
  }) {
    if (readback == null) {
      _rejectReadback('a Bengle release must state clean source readback');
    }
    for (final key in readback.keys) {
      if (!_readbackKeys.contains(key)) {
        _rejectReadback('unexpected readback field "$key"');
      }
    }
    for (final key in _readbackKeys) {
      if (!readback.containsKey(key)) {
        _rejectReadback('missing readback field "$key"');
      }
    }
    final sha7 = readback['sha7'];
    if (sha7 is! String || !_sha7Pattern.hasMatch(sha7)) {
      _rejectReadback('readback sha7 must be seven lowercase hex characters');
    }
    if (sha7 != commit.substring(0, 7)) {
      _rejectReadback('readback sha7 "$sha7" is not the commit prefix');
    }
    if (readback['dirty'] != false) {
      _rejectReadback('readback dirty must be false');
    }
  }

  @override
  void validateCompatibilityRestrictions(
    List<FirmwareCompatibilityRestriction>? restrictions,
  ) {
    if (restrictions == null || restrictions.isEmpty) return;
    for (final restriction in restrictions) {
      if (restriction.code != bengleMs24BootloaderRestrictionCode) {
        throw FirmwareReleaseFormatException(
          FirmwareReleaseRejection.invalidCompatibilityRestrictions,
          'a Bengle release states no compatibility restriction this build has '
          'evidence for beyond "$bengleMs24BootloaderRestrictionCode", got '
          '"${restriction.code}"',
        );
      }
    }
  }
}

/// The byte-header seam of the reusable package acquirer, carrying one
/// manifest's declared expectations.
final class _BengleFirmwareImageHeaderProfile
    implements FirmwareImageHeaderProfile {
  const _BengleFirmwareImageHeaderProfile(this._expectation, this._build);

  final _HeaderExpectation _expectation;
  final int _build;

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.bengle;

  @override
  String get imageFormat => bengleFirmwareImageFormat;

  @override
  void validateImageHeader(Uint8List image) {
    final header = BengleFirmwareImageHeader.verify(image);
    if (header.version != _build) {
      throw FirmwareImageHeaderRejected(
        'image version ${header.version} disagrees with manifest build $_build',
      );
    }
    _expectation.require(header);
  }
}

final class _Refusal {
  const _Refusal(this.reason, this.detail);

  final FirmwarePackageRejection reason;
  final String detail;
}

final class _Assessment {
  const _Assessment.accepted(this.expectation) : refusal = null;

  const _Assessment.refused(_Refusal this.refusal) : expectation = null;

  final _Refusal? refusal;
  final _HeaderExpectation? expectation;
}

const int _maxDetailLength = 200;

/// The published Bengle firmware source a normal build uses.
///
/// It reads release metadata anonymously and answers each requested stream on
/// its own, and it holds no tag, digest or per-release pin: the newest release
/// of that stream is selected, so a release published after a build ships is
/// reachable by that build. It never schedules a check or contacts a machine.
final class BengleFirmwareRelease implements FirmwareManagedPackageAcquirer {
  BengleFirmwareRelease({required http.Client client}) : _client = client;

  final http.Client _client;

  static const BengleFirmwareImageFormatProfile _formatProfile =
      BengleFirmwareImageFormatProfile();

  final _observed =
      <
        (FirmwareReleaseFamily, FirmwareReleaseChannel),
        FirmwareReleaseCandidate
      >{};

  late final _provider = FirmwareReleaseProvider(
    client: _client,
    imageFormatProfiles: const [_formatProfile],
  );

  /// Checks one Bengle stream, selecting the newest release published on it.
  ///
  /// Any other family is refused without reading the source: this instance
  /// answers for Bengle releases only. A selected release whose metadata fails
  /// a package contract is refused rather than reported as available, so no
  /// caller can carry it into preparation.
  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    if (family != FirmwareReleaseFamily.bengle) {
      return _refused(
        family,
        channel,
        'bengle_family: this source serves the Bengle family only',
      );
    }
    final result = await _provider.check(family: family, channel: channel);
    final candidate = result.candidate;
    if (candidate == null) return result;
    final refusal = _assess(candidate).refusal;
    if (refusal != null) return _refused(family, channel, refusal.detail);
    _observed[(family, channel)] = candidate;
    return result;
  }

  /// Acquires and verifies the exact archive the checked [candidate] names,
  /// after re-proving that candidate's own contracts.
  ///
  /// Only a candidate this instance returned for its stream may be acquired, so
  /// a forged, stale or reselected candidate is refused before any request.
  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    final assessment = _assess(candidate);
    final refusal = assessment.refusal;
    if (refusal != null) {
      return FirmwarePackageResult.rejected(refusal.reason, refusal.detail);
    }
    if (!identical(
      candidate,
      _observed[(candidate.family, candidate.channel)],
    )) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.pinnedCandidateMismatch,
        'bengle_observed_candidate: check the stream before acquisition',
      );
    }
    final expectation = assessment.expectation!;
    final acquirer = FirmwarePackageAcquirer(
      client: _client,
      imageFormatProfiles: const [_formatProfile],
      imageHeaderProfiles: [
        _BengleFirmwareImageHeaderProfile(
          expectation,
          candidate.descriptor.manifest.artifact.build,
        ),
      ],
    );
    return acquirer.acquire(candidate: candidate, cancellation: cancellation);
  }

  _Assessment _assess(FirmwareReleaseCandidate candidate) {
    final descriptor = candidate.descriptor;
    final tag = descriptor.tag;
    if (candidate.releaseTag != tag.value) {
      return const _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'bengle_descriptor_tag: the candidate does not name its own '
          'descriptor tag',
        ),
      );
    }
    if (tag.family != FirmwareReleaseFamily.bengle ||
        descriptor.machineFamily != tag.family ||
        descriptor.channel != tag.channel ||
        candidate.isPrerelease != tag.channel.isPrerelease) {
      return const _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'bengle_descriptor_stream: the release does not state one Bengle '
          'family, channel and prerelease state',
        ),
      );
    }
    if (candidate.archiveByteLength != descriptor.archive.byteLength ||
        candidate.archiveSha256 != descriptor.archive.sha256) {
      return const _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'bengle_descriptor_archive: the candidate archive is not the archive '
          'its descriptor names',
        ),
      );
    }

    final artifact = descriptor.manifest.artifact;
    if (artifact.imageFormat != bengleFirmwareImageFormat ||
        artifact.imageVariant !=
            FirmwareReleaseImageVariant.normalApplication ||
        artifact.machineFamily != tag.family ||
        artifact.channel != tag.channel) {
      return const _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.unsupportedImageFormat,
          'bengle_image_variant: the release does not state one '
          'normal-application Bengle image in this format',
        ),
      );
    }

    final _HeaderExpectation expectation;
    try {
      expectation = _HeaderExpectation.parse(artifact.header);
      _formatProfile.validateSourceReadback(
        artifact.source.readback,
        commit: artifact.source.commit,
      );
      _formatProfile.validateCompatibilityRestrictions(
        artifact.compatibilityRestrictions,
      );
    } on FirmwareReleaseFormatException catch (error) {
      return _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.manifestRejected,
          'bengle_manifest: ${error.reason.code}',
        ),
      );
    }
    if (artifact.compatibilityRestrictions?.isNotEmpty == true &&
        !expectation.isCompressed) {
      return _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.manifestRejected,
          'bengle_manifest_restriction: the release declares '
          '$bengleMs24BootloaderRestrictionCode for an image without the '
          'compressed marker',
        ),
      );
    }
    if (artifact.byteLength != expectation.imageByteCount) {
      return _Assessment.refused(
        _Refusal(
          FirmwarePackageRejection.manifestRejected,
          'bengle_manifest_agreement: image byteLength ${artifact.byteLength} '
          'is not the ${expectation.imageByteCount} bytes its declared header '
          'needs',
        ),
      );
    }
    return _Assessment.accepted(expectation);
  }

  FirmwareReleaseCheck _refused(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
    String detail,
  ) => FirmwareReleaseCheck(
    family: family,
    channel: channel,
    status: FirmwareReleaseCheckStatus.failed,
    issue: FirmwareReleaseCheckIssue.selectedReleaseMalformed,
    detail: detail.length <= _maxDetailLength
        ? detail
        : '${detail.substring(0, _maxDetailLength)}...',
  );
}
