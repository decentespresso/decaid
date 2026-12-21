import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

const String syntheticDe1ImageFormat = 'de1-provisional';
const String syntheticBengleImageFormat = 'bengle-provisional';

const String fixtureArchiveSha256 =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const String fixtureImageSha256 =
    'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
const String fixtureSourceRepository = 'decentespresso/de1firmware';
const String fixtureSourceCommit = 'fedcba9876543210fedcba9876543210fedcba98';

const int fixtureArchiveByteLength = 475136;
const int fixtureImageByteLength = 463872;

const Set<String> provisionalRestrictionCodes = {'provisional_restriction'};

Map<String, Object?> provisionalDe1HeaderJson() => <String, Object?>{
  'provisionalBoardMarker': 1,
  'provisionalBodyByteCount': 400000,
  'provisionalCpuByteCount': 200000,
};

Map<String, Object?> provisionalBengleHeaderJson() => <String, Object?>{
  'provisionalComponentMarker': 'provisional-component',
  'provisionalEncryptedImage': true,
};

Map<String, Object?> provisionalReadbackJson({
  int commitPrefixLength = 7,
  Map<String, Object?> dirty = const <String, Object?>{
    'kind': 'suffix',
    'value': '-dirty',
  },
}) => <String, Object?>{
  'commitPrefixLength': commitPrefixLength,
  'dirty': dirty,
};

String syntheticImageFormatFor(String family) =>
    family == 'bengle' ? syntheticBengleImageFormat : syntheticDe1ImageFormat;

List<String> provisionalModelsFor(String family) =>
    family == 'bengle' ? const ['Bengle'] : const ['DE1Pro', 'DE1XL'];

Map<String, Object?> validArtifactJson({
  String family = 'de1',
  String channel = 'stable',
  String imagePath = 'images/provisional-image.bin',
}) => <String, Object?>{
  'id': 'provisional-$family-$channel',
  'machineFamily': family,
  'channel': channel,
  'supportedModels': provisionalModelsFor(family),
  'build': 1358,
  'versionLabel': '1358',
  'imageFormat': syntheticImageFormatFor(family),
  'imageVariant': 'normal-application',
  'imagePath': imagePath,
  'byteLength': fixtureImageByteLength,
  'sha256': fixtureImageSha256,
  'releaseNotes': 'Provisional fixture release notes.',
  'source': <String, Object?>{
    'repository': fixtureSourceRepository,
    'commit': fixtureSourceCommit,
    'readback': provisionalReadbackJson(),
  },
  'header': family == 'bengle'
      ? provisionalBengleHeaderJson()
      : provisionalDe1HeaderJson(),
  'compatibility': <String, Object?>{
    'restrictions': [
      <String, Object?>{
        'code': 'provisional_restriction',
        'reason': 'Provisional fixture restriction.',
      },
    ],
  },
};

Map<String, Object?> validManifestJson({
  String family = 'de1',
  String channel = 'stable',
}) => <String, Object?>{
  'schemaVersion': 1,
  'artifacts': [validArtifactJson(family: family, channel: channel)],
};

Map<String, Object?> validDescriptorJson({
  String family = 'de1',
  String channel = 'stable',
  String releaseVersion = '1.2.3',
}) {
  final tag = '$family-$channel-v$releaseVersion';
  return <String, Object?>{
    'schemaVersion': 1,
    'releaseTag': tag,
    'machineFamily': family,
    'channel': channel,
    'releaseVersion': releaseVersion,
    'archive': <String, Object?>{
      'fileName': 'firmware-$tag.zip',
      'byteLength': fixtureArchiveByteLength,
      'sha256': fixtureArchiveSha256,
    },
    'manifest': validManifestJson(family: family, channel: channel),
  };
}

final class ProvisionalDe1ImageFormatProfile
    implements FirmwareImageFormatProfile {
  const ProvisionalDe1ImageFormatProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.de1;

  @override
  String get imageFormat => syntheticDe1ImageFormat;

  @override
  void validateHeaderExpectation(Map<String, Object?> header) =>
      _requirePositiveIntFields(header, const {
        'provisionalBoardMarker',
        'provisionalBodyByteCount',
        'provisionalCpuByteCount',
      });

  @override
  void validateSourceReadback(
    Map<String, Object?>? readback, {
    required String commit,
  }) => _requireProvisionalReadback(readback, commit);

  @override
  void validateCompatibilityRestrictions(
    List<FirmwareCompatibilityRestriction>? restrictions,
  ) => _requireProvisionalRestrictions(restrictions);
}

final class ProvisionalBengleImageFormatProfile
    implements FirmwareImageFormatProfile {
  const ProvisionalBengleImageFormatProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.bengle;

  @override
  String get imageFormat => syntheticBengleImageFormat;

  @override
  void validateHeaderExpectation(Map<String, Object?> header) {
    _requireExactFields(header, const {
      'provisionalComponentMarker',
      'provisionalEncryptedImage',
    }, _rejectHeader);
    final marker = header['provisionalComponentMarker'];
    if (marker is! String || marker.isEmpty) {
      _rejectHeader('provisionalComponentMarker must be a non-empty string');
    }
    if (header['provisionalEncryptedImage'] is! bool) {
      _rejectHeader('provisionalEncryptedImage must be a boolean');
    }
  }

  @override
  void validateSourceReadback(
    Map<String, Object?>? readback, {
    required String commit,
  }) => _requireProvisionalReadback(readback, commit);

  @override
  void validateCompatibilityRestrictions(
    List<FirmwareCompatibilityRestriction>? restrictions,
  ) => _requireProvisionalRestrictions(restrictions);
}

const List<FirmwareImageFormatProfile> provisionalImageFormatProfiles = [
  ProvisionalDe1ImageFormatProfile(),
  ProvisionalBengleImageFormatProfile(),
];

void _requireProvisionalReadback(
  Map<String, Object?>? readback,
  String commit,
) {
  if (readback == null) return;
  _requireExactFields(readback, const {
    'commitPrefixLength',
    'dirty',
  }, _rejectReadback);
  final prefixLength = readback['commitPrefixLength'];
  if (prefixLength is! int ||
      prefixLength < 1 ||
      prefixLength > commit.length) {
    _rejectReadback(
      'commitPrefixLength must be between 1 and ${commit.length}',
    );
  }
  final dirty = readback['dirty'];
  if (dirty is! Map) {
    _rejectReadback('dirty must state an encoding');
  }
  final encoding = Map<String, Object?>.from(dirty);
  final isValid = switch (encoding['kind']) {
    'suffix' =>
      encoding.length == 2 &&
          encoding['value'] is String &&
          (encoding['value']! as String).isNotEmpty,
    'bit' =>
      encoding.length == 2 &&
          encoding['mask'] is int &&
          (encoding['mask']! as int) > 0,
    _ => false,
  };
  if (!isValid) {
    _rejectReadback(
      'dirty encoding "${encoding['kind']}" is not a provisional encoding',
    );
  }
}

void _requireProvisionalRestrictions(
  List<FirmwareCompatibilityRestriction>? restrictions,
) {
  for (final restriction
      in restrictions ?? const <FirmwareCompatibilityRestriction>[]) {
    if (!provisionalRestrictionCodes.contains(restriction.code)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidCompatibilityRestrictions,
        'compatibility restriction "${restriction.code}" is not a '
        'provisional restriction',
      );
    }
  }
}

void _requirePositiveIntFields(Map<String, Object?> header, Set<String> keys) {
  _requireExactFields(header, keys, _rejectHeader);
  for (final key in keys) {
    final value = header[key];
    if (value is! int || value <= 0) {
      _rejectHeader('$key must be a positive integer');
    }
  }
}

void _requireExactFields(
  Map<String, Object?> fields,
  Set<String> keys,
  Never Function(String message) reject,
) {
  for (final key in fields.keys) {
    if (!keys.contains(key)) {
      reject('unexpected field "$key"');
    }
  }
  for (final key in keys) {
    if (!fields.containsKey(key)) {
      reject('missing field "$key"');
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
