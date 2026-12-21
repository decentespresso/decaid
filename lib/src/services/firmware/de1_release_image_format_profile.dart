import 'package:reaprime/src/services/firmware/de1_firmware_header.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

const String de1ReleaseImageFormat = 'de1';

const Set<String> de1ReleaseHeaderKeys = {
  'expectedHeaderBoardMarker',
  'expectedBodyByteCount',
  'expectedCpuByteCount',
};

final class De1ReleaseImageFormatProfile implements FirmwareImageFormatProfile {
  const De1ReleaseImageFormatProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.de1;

  @override
  String get imageFormat => de1ReleaseImageFormat;

  @override
  void validateHeaderExpectation(Map<String, Object?> header) {
    for (final key in header.keys) {
      if (!de1ReleaseHeaderKeys.contains(key)) {
        _rejectHeader('unexpected field "$key"');
      }
    }
    for (final key in de1ReleaseHeaderKeys) {
      if (!header.containsKey(key)) {
        _rejectHeader('missing field "$key"');
      }
    }
    final marker = header['expectedHeaderBoardMarker'];
    if (marker is! int || marker != De1FirmwareHeader.de1BoardMarker) {
      _rejectHeader(
        'expectedHeaderBoardMarker must be ${De1FirmwareHeader.de1BoardMarker}',
      );
    }
    final bodyByteCount = header['expectedBodyByteCount'];
    if (bodyByteCount is! int ||
        bodyByteCount <= 0 ||
        bodyByteCount > De1FirmwareHeader.maxCanonicalBodyByteLength) {
      _rejectHeader(
        'expectedBodyByteCount must be between 1 and '
        '${De1FirmwareHeader.maxCanonicalBodyByteLength}',
      );
    }
    final cpuByteCount = header['expectedCpuByteCount'];
    if (cpuByteCount is! int ||
        cpuByteCount <= 0 ||
        cpuByteCount > bodyByteCount) {
      _rejectHeader(
        'expectedCpuByteCount must be between 1 and the expected body byte '
        'count',
      );
    }
  }

  @override
  void validateSourceReadback(
    Map<String, Object?>? readback, {
    required String commit,
  }) {
    if (readback == null) return;
    throw const FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidSourceReadback,
      'a published DE1 release states no readback metadata this build can '
      'verify',
    );
  }

  @override
  void validateCompatibilityRestrictions(
    List<FirmwareCompatibilityRestriction>? restrictions,
  ) {
    if (restrictions == null || restrictions.isEmpty) return;
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidCompatibilityRestrictions,
      'a published DE1 release states no compatibility restrictions this '
      'build has evidence for, got "${restrictions.first.code}"',
    );
  }
}

Never _rejectHeader(String message) => throw FirmwareReleaseFormatException(
  FirmwareReleaseRejection.invalidHeaderExpectation,
  message,
);
