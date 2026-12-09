// ignore_for_file: prefer_initializing_formals

/// Optional host-side pin for one supervised Bengle pilot release.
///
/// It answers for exactly one release already published on the official Bengle
/// nightly stream of [firmwareReleaseRepository], pinned by its exact tag and by
/// the SHA-256 of its descriptor taken out of band. The descriptor pins the
/// archive and the image, so pinning its digest pins those too.
///
/// Only the opt-in native tester registers this profile. It reads release
/// metadata anonymously and refuses the stream when the newest release differs
/// from the pinned tag. It never schedules a check or contacts a machine.
///
/// What it proves is bounded by what a host can prove without the producer's
/// keys. It verifies the public header, the 1 KiB block geometry, the 4 KiB
/// header and checksum region, the per-block and image-wide checksums as stored,
/// the exact image length those fields require, and agreement between the
/// manifest and those bytes. It does not decrypt the payload and therefore
/// checks no decrypted-payload checksum, and it makes no claim about a variant
/// that the release manifest does not state: a factory or bootloader image is
/// refused by the shared manifest model and by the exact digest pins, never by
/// classifying these bytes.
library;

import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:reaprime/src/services/firmware/de1_firmware_header.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// The image format this pilot accepts. A manifest stating any other format has
/// no profile here and is refused rather than reinterpreted.
const String benglePilotImageFormat = 'bengle';

/// The complete header vocabulary a pilot manifest must state, and the only
/// vocabulary it may state.
const Set<String> benglePilotHeaderKeys = {
  'expectedHeaderBoardMarker',
  'expectedBodyByteCount',
  'expectedCpuByteCount',
  'expectedBleByteCount',
};

/// The board marker of an uncompressed normal-application image.
///
/// A compressed image sets a flag inside this word, so only the exact value is
/// accepted; the flag is not masked off.
const int benglePilotBoardMarker = 0xBE100001;

/// Hard wall on the declared body byte count.
const int benglePilotMaxBodyByteCount =
    De1FirmwareHeader.maxBengleFirmwareImageByteLength -
    benglePilotHeaderRegionByteCount;

/// Hard wall on the declared CPU segment byte count.
const int benglePilotMaxCpuByteCount = 1024 * (512 - 128);

/// Alignment the format requires of each declared segment.
const int benglePilotSegmentAlignment = 32;

/// Payload block size the per-block checksums are computed over.
const int benglePilotBlockByteCount = 1024;

/// Entries in the fixed checksum table that follows the header.
const int benglePilotChecksumTableEntries = 1008;

/// Bytes of the public header that precedes the checksum table.
const int benglePilotHeaderByteCount = 64;

/// Bytes of the header and checksum region that precedes the payload.
const int benglePilotHeaderRegionByteCount =
    benglePilotHeaderByteCount + benglePilotChecksumTableEntries * 4;

/// The only image bytes a supervised pilot caller may show or carry forward.
///
/// [verify] interprets the public header of one image and proves the geometry,
/// the length and the checksums the stored bytes carry. It does not decrypt
/// anything and does not claim which variant produced the bytes.
final class BenglePilotImageHeader {
  const BenglePilotImageHeader._({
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

  /// The board marker word, accepted only as [benglePilotBoardMarker].
  final int boardMarker;

  /// The monotonic numeric version the producer stamped.
  final int version;

  /// Declared payload bytes after the header and checksum region.
  final int bodyByteCount;

  /// Declared CPU segment bytes, at the start of the payload.
  final int cpuByteCount;

  /// Declared BLE segment bytes, immediately after the CPU segment.
  final int bleByteCount;

  /// Checksum over the header fields that precede it.
  final int headerSum;

  /// Whether the stored bytes fill this header's declared block grid.
  int get imageByteCount => _imageByteCountForBody(bodyByteCount);

  /// Proves [image] is one complete, self-consistent image of this format,
  /// throwing [FirmwareImageHeaderRejected] naming the first check that failed.
  static BenglePilotImageHeader verify(Uint8List image) {
    if (image.length < benglePilotHeaderRegionByteCount) {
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

    if (boardMarker != benglePilotBoardMarker) {
      throw FirmwareImageHeaderRejected(
        'board marker 0x${boardMarker.toRadixString(16).padLeft(8, '0')} is '
        'not the raw application marker',
      );
    }
    if (bodyByteCount <= 0 || bodyByteCount > benglePilotMaxBodyByteCount) {
      throw FirmwareImageHeaderRejected(
        'body byte count $bodyByteCount is outside 1..'
        '$benglePilotMaxBodyByteCount',
      );
    }
    if (cpuByteCount <= 0 ||
        cpuByteCount > benglePilotMaxCpuByteCount ||
        cpuByteCount % benglePilotSegmentAlignment != 0 ||
        cpuByteCount > bodyByteCount) {
      throw FirmwareImageHeaderRejected(
        'cpu byte count $cpuByteCount is not an aligned segment inside the body',
      );
    }
    if (bleByteCount <= 0 ||
        bleByteCount % benglePilotSegmentAlignment != 0 ||
        cpuByteCount + bleByteCount > bodyByteCount) {
      throw FirmwareImageHeaderRejected(
        'ble byte count $bleByteCount is not an aligned non-empty segment '
        'inside the body',
      );
    }
    if (version <= 0) {
      throw FirmwareImageHeaderRejected(
        'version $version is not a positive build number',
      );
    }

    final blockCount =
        (bodyByteCount + benglePilotBlockByteCount - 1) ~/
        benglePilotBlockByteCount;
    final expectedByteCount =
        benglePilotHeaderRegionByteCount +
        blockCount * benglePilotBlockByteCount;
    if (image.length != expectedByteCount) {
      throw FirmwareImageHeaderRejected(
        'image is ${image.length} bytes but its declared body needs '
        '$expectedByteCount',
      );
    }
    if (_checksumOf(image, 0, benglePilotHeaderByteCount - 4) != headerSum) {
      throw const FirmwareImageHeaderRejected(
        'header checksum does not match the header fields',
      );
    }

    for (var block = 0; block < blockCount; block++) {
      final stored = field(benglePilotHeaderByteCount + block * 4);
      final payloadStart =
          benglePilotHeaderRegionByteCount + block * benglePilotBlockByteCount;
      final computed = _checksumOf(
        image,
        payloadStart,
        payloadStart + benglePilotBlockByteCount,
      );
      if (stored != computed) {
        throw FirmwareImageHeaderRejected(
          'block checksum $block does not match its payload block',
        );
      }
    }
    for (
      var entry = blockCount;
      entry < benglePilotChecksumTableEntries;
      entry++
    ) {
      if (field(benglePilotHeaderByteCount + entry * 4) != 0) {
        throw FirmwareImageHeaderRejected(
          'unused checksum entry $entry is not zero',
        );
      }
    }
    if (_checksumOf(image, benglePilotHeaderByteCount, image.length) !=
        checkSum) {
      throw const FirmwareImageHeaderRejected(
        'image checksum does not match its checksum table and payload',
      );
    }

    return BenglePilotImageHeader._(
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
    benglePilotHeaderRegionByteCount +
    ((bodyByteCount + benglePilotBlockByteCount - 1) ~/
            benglePilotBlockByteCount) *
        benglePilotBlockByteCount;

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
final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

const Set<String> _readbackKeys = {'sha7', 'dirty'};

/// The header expectations one pilot manifest states, validated once.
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

  int get imageByteCount => _imageByteCountForBody(bodyByteCount);

  static _HeaderExpectation parse(Map<String, Object?> header) {
    for (final key in header.keys) {
      if (!benglePilotHeaderKeys.contains(key)) {
        _rejectHeader('unexpected field "$key"');
      }
    }
    for (final key in benglePilotHeaderKeys) {
      if (!header.containsKey(key)) {
        _rejectHeader('missing field "$key"');
      }
    }
    final boardMarker = header['expectedHeaderBoardMarker'];
    if (boardMarker is! int || boardMarker != benglePilotBoardMarker) {
      _rejectHeader(
        'expectedHeaderBoardMarker must be $benglePilotBoardMarker',
      );
    }
    final bodyByteCount = header['expectedBodyByteCount'];
    if (bodyByteCount is! int ||
        bodyByteCount <= 0 ||
        bodyByteCount > benglePilotMaxBodyByteCount) {
      _rejectHeader(
        'expectedBodyByteCount must be between 1 and '
        '$benglePilotMaxBodyByteCount',
      );
    }
    final cpuByteCount = header['expectedCpuByteCount'];
    if (cpuByteCount is! int ||
        cpuByteCount <= 0 ||
        cpuByteCount > benglePilotMaxCpuByteCount ||
        cpuByteCount % benglePilotSegmentAlignment != 0 ||
        cpuByteCount > bodyByteCount) {
      _rejectHeader(
        'expectedCpuByteCount must be an aligned segment no larger than the '
        'expected body byte count',
      );
    }
    final bleByteCount = header['expectedBleByteCount'];
    if (bleByteCount is! int ||
        bleByteCount <= 0 ||
        bleByteCount % benglePilotSegmentAlignment != 0 ||
        cpuByteCount + bleByteCount > bodyByteCount) {
      _rejectHeader(
        'expectedBleByteCount must be an aligned non-empty segment that fits '
        'beside the expected CPU segment inside the expected body',
      );
    }
    return _HeaderExpectation(
      boardMarker: boardMarker,
      bodyByteCount: bodyByteCount,
      cpuByteCount: cpuByteCount,
      bleByteCount: bleByteCount,
    );
  }

  void require(BenglePilotImageHeader header) {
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

/// The metadata contract of one pilot release: the published header vocabulary
/// and a clean source readback, with no restriction code this build has no
/// evidence for.
final class BenglePilotImageFormatProfile
    implements FirmwareImageFormatProfile {
  const BenglePilotImageFormatProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.bengle;

  @override
  String get imageFormat => benglePilotImageFormat;

  @override
  void validateHeaderExpectation(Map<String, Object?> header) =>
      _HeaderExpectation.parse(header);

  @override
  void validateSourceReadback(
    Map<String, Object?>? readback, {
    required String commit,
  }) {
    if (readback == null) {
      _rejectReadback('a pilot release must state clean source readback');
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
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidCompatibilityRestrictions,
      'a pilot release states no compatibility restriction this build has '
      'evidence for, got "${restrictions.first.code}"',
    );
  }
}

/// The byte-header seam of the reusable package acquirer, carrying one
/// manifest's declared expectations.
final class _BenglePilotImageHeaderProfile
    implements FirmwareImageHeaderProfile {
  const _BenglePilotImageHeaderProfile(this._expectation, this._build);

  final _HeaderExpectation _expectation;
  final int _build;

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.bengle;

  @override
  String get imageFormat => benglePilotImageFormat;

  @override
  void validateImageHeader(Uint8List image) {
    final header = BenglePilotImageHeader.verify(image);
    if (header.version != _build) {
      throw FirmwareImageHeaderRejected(
        'image version ${header.version} disagrees with manifest build $_build',
      );
    }
    _expectation.require(header);
  }
}

final class _PinRefusal {
  const _PinRefusal(this.reason, this.detail);

  final FirmwarePackageRejection reason;
  final String detail;
}

final class _PinAssessment {
  const _PinAssessment.accepted(this.expectation) : refusal = null;

  const _PinAssessment.refused(_PinRefusal this.refusal) : expectation = null;

  final _PinRefusal? refusal;
  final _HeaderExpectation? expectation;
}

const int _maxDetailLength = 200;

/// One supervised pilot pin: a Bengle nightly release, its exact tag and the
/// out-of-band SHA-256 of its descriptor.
final class BenglePilotRelease implements FirmwareManagedPackageAcquirer {
  BenglePilotRelease({
    required http.Client client,
    required String tag,
    required String descriptorSha256,
  }) : _client = client,
       _pin = _requirePinnedTag(tag),
       _pinDigest = _requireDescriptorDigest(descriptorSha256);

  final http.Client _client;
  final FirmwareReleaseTag _pin;
  final String _pinDigest;

  static const BenglePilotImageFormatProfile _formatProfile =
      BenglePilotImageFormatProfile();

  FirmwareReleaseCandidate? _checkedCandidate;

  /// The exact release tag this instance answers for.
  FirmwareReleaseTag get pinnedTag => _pin;

  /// The exact descriptor SHA-256 this instance answers for.
  String get pinnedDescriptorSha256 => _pinDigest;

  late final _releaseProvider = FirmwareReleaseProvider(
    client: _client,
    imageFormatProfiles: const [_formatProfile],
  );

  /// Checks the pinned stream.
  ///
  /// A stream other than the pinned one, or a newest valid release that is not
  /// the pinned tag or whose descriptor bytes are not the pinned digest, is
  /// refused: the result carries no candidate and is not a complete answer, so
  /// no caller can read it as the stream being current.
  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    if (family != _pin.family || channel != _pin.channel) {
      return _refused(
        family,
        channel,
        'pilot_stream: this pin answers only "${_pin.value}"',
      );
    }
    _checkedCandidate = null;
    final result = await _releaseProvider.check(
      family: family,
      channel: channel,
    );
    final candidate = result.candidate;
    if (candidate == null) return result;
    final assessment = _assess(candidate);
    final refusal = assessment.refusal;
    if (refusal != null) return _refused(family, channel, refusal.detail);
    _checkedCandidate = candidate;
    return result;
  }

  /// Acquires and verifies the exact archive [candidate] pins, after re-proving
  /// that candidate against this pin.
  ///
  /// Only the candidate returned by this instance's check has a proven
  /// descriptor digest.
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
    if (!identical(candidate, _checkedCandidate)) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.pinnedCandidateMismatch,
        'pilot_pin_descriptor: check the exact release before acquisition',
      );
    }
    final expectation = assessment.expectation!;
    final acquirer = FirmwarePackageAcquirer(
      client: _client,
      imageFormatProfiles: const [_formatProfile],
      imageHeaderProfiles: [
        _BenglePilotImageHeaderProfile(
          expectation,
          candidate.descriptor.manifest.artifact.build,
        ),
      ],
    );
    return acquirer.acquire(candidate: candidate, cancellation: cancellation);
  }

  _PinAssessment _assess(FirmwareReleaseCandidate candidate) {
    final descriptor = candidate.descriptor;
    if (candidate.releaseTag != _pin.value || descriptor.tag != _pin) {
      return _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'pilot_pin_tag: release "${candidate.releaseTag}" is not the pinned '
          '"${_pin.value}"',
        ),
      );
    }
    if (candidate.isPrerelease != _pin.channel.isPrerelease ||
        descriptor.machineFamily != _pin.family ||
        descriptor.channel != _pin.channel) {
      return const _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'pilot_pin_channel: release is not a prerelease of the pinned stream',
        ),
      );
    }
    if (candidate.descriptorSha256 != _pinDigest) {
      return const _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'pilot_pin_descriptor: descriptor bytes are not the pinned digest',
        ),
      );
    }
    if (candidate.archiveByteLength != descriptor.archive.byteLength ||
        candidate.archiveSha256 != descriptor.archive.sha256) {
      return const _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.pinnedCandidateMismatch,
          'pilot_pin_archive: candidate archive is not the archive the pinned '
          'descriptor names',
        ),
      );
    }

    final artifact = descriptor.manifest.artifact;
    if (artifact.imageFormat != benglePilotImageFormat ||
        artifact.imageVariant !=
            FirmwareReleaseImageVariant.normalApplication ||
        artifact.machineFamily != _pin.family ||
        artifact.channel != _pin.channel) {
      return const _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.unsupportedImageFormat,
          'pilot_image_variant: the release does not state one uncompressed '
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
      return _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.manifestRejected,
          'pilot_manifest: ${error.reason.code}',
        ),
      );
    }
    if (artifact.byteLength != expectation.imageByteCount) {
      return _PinAssessment.refused(
        _PinRefusal(
          FirmwarePackageRejection.manifestRejected,
          'pilot_manifest_agreement: image byteLength ${artifact.byteLength} is '
          'not the ${expectation.imageByteCount} bytes its declared header '
          'needs',
        ),
      );
    }
    return _PinAssessment.accepted(expectation);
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

FirmwareReleaseTag _requirePinnedTag(String tag) {
  final FirmwareReleaseTag parsed;
  try {
    parsed = FirmwareReleaseTag.parse(tag);
  } on FirmwareReleaseFormatException catch (error) {
    throw ArgumentError.value(tag, 'tag', error.message);
  }
  if (parsed.family != FirmwareReleaseFamily.bengle ||
      parsed.channel != FirmwareReleaseChannel.nightly) {
    throw ArgumentError.value(
      tag,
      'tag',
      'this pilot pins one Bengle nightly release',
    );
  }
  return parsed;
}

String _requireDescriptorDigest(String digest) {
  if (!_sha256Pattern.hasMatch(digest)) {
    throw ArgumentError.value(
      digest,
      'descriptorSha256',
      'must be 64 lowercase hex characters',
    );
  }
  return digest;
}
