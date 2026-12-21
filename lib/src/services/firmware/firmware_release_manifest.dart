import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';

/// Schema version of the remote release descriptor published beside a firmware
/// archive. Unknown versions are rejected rather than parsed best-effort.
const int firmwareReleaseDescriptorSchemaVersion = 1;

/// Schema version of the release manifest embedded at the root of a firmware
/// archive. This is a separate contract from the bundled catalog schema.
const int firmwareReleaseManifestSchemaVersion = 1;

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

const Set<String> _compatibilityKeys = {'restrictions'};

/// Machine families that own an independent firmware release stream.
enum FirmwareReleaseFamily {
  de1('de1'),
  bengle('bengle');

  const FirmwareReleaseFamily(this.wireName);

  final String wireName;

  static FirmwareReleaseFamily? tryParse(String value) =>
      values.firstWhereOrNull((family) => family.wireName == value);
}

/// Firmware release channels. Each family publishes one stream per channel.
enum FirmwareReleaseChannel {
  stable('stable'),
  nightly('nightly');

  const FirmwareReleaseChannel(this.wireName);

  final String wireName;

  /// Stable releases are never GitHub prereleases; nightly releases always are.
  bool get isPrerelease => this == FirmwareReleaseChannel.nightly;

  static FirmwareReleaseChannel? tryParse(String value) =>
      values.firstWhereOrNull((channel) => channel.wireName == value);
}

/// Image variants a managed release may carry. Only the normal application
/// image is a supported payload; factory and bootloader images are not.
enum FirmwareReleaseImageVariant {
  normalApplication('normal-application');

  const FirmwareReleaseImageVariant(this.wireName);

  final String wireName;

  static FirmwareReleaseImageVariant? tryParse(String value) =>
      values.firstWhereOrNull((variant) => variant.wireName == value);
}

/// Named reasons a remote release contract can be rejected. Codes are stable
/// identifiers so later slices can surface them without re-deriving text.
enum FirmwareReleaseRejection {
  unsupportedDescriptorSchemaVersion('unsupported_descriptor_schema_version'),
  unsupportedManifestSchemaVersion('unsupported_manifest_schema_version'),
  invalidReleaseTag('invalid_release_tag'),
  invalidReleaseVersion('invalid_release_version'),
  unknownMachineFamily('unknown_machine_family'),
  unknownChannel('unknown_channel'),
  machineFamilyTagMismatch('machine_family_tag_mismatch'),
  channelTagMismatch('channel_tag_mismatch'),
  releaseVersionTagMismatch('release_version_tag_mismatch'),
  selectedReleaseMismatch('selected_release_mismatch'),
  prereleaseFlagMismatch('prerelease_flag_mismatch'),
  archiveFileNameMismatch('archive_file_name_mismatch'),
  invalidArchiveByteLength('invalid_archive_byte_length'),
  invalidArchiveSha256('invalid_archive_sha256'),
  missingAssetName('missing_asset_name'),
  unexpectedAssetName('unexpected_asset_name'),
  duplicateAssetName('duplicate_asset_name'),
  manifestMismatch('manifest_mismatch'),
  manifestArtifactCount('manifest_artifact_count'),
  invalidArtifactId('invalid_artifact_id'),
  artifactFamilyMismatch('artifact_family_mismatch'),
  artifactChannelMismatch('artifact_channel_mismatch'),
  unsupportedImageFormat('unsupported_image_format'),
  unsupportedImageVariant('unsupported_image_variant'),
  invalidSupportedModels('invalid_supported_models'),
  invalidNumericMetadata('invalid_numeric_metadata'),
  invalidVersionLabel('invalid_version_label'),
  invalidImageDigest('invalid_image_digest'),
  invalidImagePath('invalid_image_path'),
  invalidSourceRepository('invalid_source_repository'),
  invalidSourceCommit('invalid_source_commit'),
  invalidSourceReadback('invalid_source_readback'),
  invalidHeaderExpectation('invalid_header_expectation'),
  invalidCompatibilityRestrictions('invalid_compatibility_restrictions'),
  missingField('missing_field'),
  unknownField('unknown_field'),
  invalidFieldType('invalid_field_type');

  const FirmwareReleaseRejection(this.code);

  final String code;
}

final class FirmwareReleaseFormatException extends FormatException {
  const FirmwareReleaseFormatException(this.reason, String message)
    : super(message);

  final FirmwareReleaseRejection reason;

  @override
  String toString() =>
      'FirmwareReleaseFormatException(${reason.code}): $message';
}

/// A strict SemVer 2.0.0 release version.
///
/// [compareTo] implements SemVer precedence, so build metadata never affects
/// ordering. Equality does include build metadata, because two versions that
/// differ only in build metadata are distinct releases.
final class FirmwareReleaseVersion
    implements Comparable<FirmwareReleaseVersion> {
  const FirmwareReleaseVersion._({
    required this.major,
    required this.minor,
    required this.patch,
    this.preRelease = const [],
    this.build = const [],
  });

  final int major;
  final int minor;
  final int patch;
  final List<String> preRelease;
  final List<String> build;

  static final RegExp _pattern = RegExp(
    r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
    r'(?:-((?:0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)'
    r'(?:\.(?:0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*))?'
    r'(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$',
  );

  static final RegExp _numericIdentifier = RegExp(r'^[0-9]+$');

  static FirmwareReleaseVersion parse(String value) {
    final match = _pattern.firstMatch(value);
    if (match == null) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidReleaseVersion,
        'releaseVersion "$value" is not strict SemVer '
        'MAJOR.MINOR.PATCH[-PRERELEASE][+BUILD]',
      );
    }
    return FirmwareReleaseVersion._(
      major: _component(match.group(1)!, value),
      minor: _component(match.group(2)!, value),
      patch: _component(match.group(3)!, value),
      preRelease: List<String>.unmodifiable(
        match.group(4)?.split('.') ?? const <String>[],
      ),
      build: List<String>.unmodifiable(
        match.group(5)?.split('.') ?? const <String>[],
      ),
    );
  }

  static int _component(String text, String value) {
    final component = int.tryParse(text);
    if (component == null) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidReleaseVersion,
        'releaseVersion "$value" numeric component "$text" is out of range',
      );
    }
    return component;
  }

  bool get isPreRelease => preRelease.isNotEmpty;

  @override
  int compareTo(FirmwareReleaseVersion other) {
    if (major != other.major) return _sign(major.compareTo(other.major));
    if (minor != other.minor) return _sign(minor.compareTo(other.minor));
    if (patch != other.patch) return _sign(patch.compareTo(other.patch));
    if (preRelease.isEmpty && other.preRelease.isEmpty) return 0;
    if (preRelease.isEmpty) return 1;
    if (other.preRelease.isEmpty) return -1;
    return _compareIdentifiers(preRelease, other.preRelease);
  }

  static int _compareIdentifiers(List<String> left, List<String> right) {
    final shared = left.length < right.length ? left.length : right.length;
    for (var index = 0; index < shared; index++) {
      final compared = _compareIdentifier(left[index], right[index]);
      if (compared != 0) return compared;
    }
    return _sign(left.length.compareTo(right.length));
  }

  static int _compareIdentifier(String left, String right) {
    final leftNumeric = _numericIdentifier.hasMatch(left);
    final rightNumeric = _numericIdentifier.hasMatch(right);
    if (leftNumeric && rightNumeric) {
      if (left.length != right.length) {
        return left.length < right.length ? -1 : 1;
      }
      return _sign(left.compareTo(right));
    }
    if (leftNumeric) return -1;
    if (rightNumeric) return 1;
    return _sign(left.compareTo(right));
  }

  static int _sign(int value) => value < 0 ? -1 : (value > 0 ? 1 : 0);

  @override
  String toString() {
    final buffer = StringBuffer('$major.$minor.$patch');
    if (preRelease.isNotEmpty) buffer.write('-${preRelease.join('.')}');
    if (build.isNotEmpty) buffer.write('+${build.join('.')}');
    return buffer.toString();
  }

  @override
  bool operator ==(Object other) =>
      other is FirmwareReleaseVersion &&
      major == other.major &&
      minor == other.minor &&
      patch == other.patch &&
      const ListEquality<String>().equals(preRelease, other.preRelease) &&
      const ListEquality<String>().equals(build, other.build);

  @override
  int get hashCode => Object.hash(
    major,
    minor,
    patch,
    Object.hashAll(preRelease),
    Object.hashAll(build),
  );
}

/// A stream tag of the form `<family>-<channel>-v<releaseVersion>`.
final class FirmwareReleaseTag {
  const FirmwareReleaseTag._({
    required this.value,
    required this.family,
    required this.channel,
    required this.releaseVersion,
  });

  final String value;
  final FirmwareReleaseFamily family;
  final FirmwareReleaseChannel channel;
  final FirmwareReleaseVersion releaseVersion;

  static final RegExp _pattern = RegExp(
    r'^(' +
        FirmwareReleaseFamily.values
            .map((family) => family.wireName)
            .join('|') +
        r')-(' +
        FirmwareReleaseChannel.values
            .map((channel) => channel.wireName)
            .join('|') +
        r')-v(.+)$',
  );

  static FirmwareReleaseTag parse(String value) {
    final match = _pattern.firstMatch(value);
    final family = FirmwareReleaseFamily.tryParse(match?.group(1) ?? '');
    final channel = FirmwareReleaseChannel.tryParse(match?.group(2) ?? '');
    if (match == null || family == null || channel == null) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidReleaseTag,
        'release tag "$value" does not match '
        '<family>-<channel>-v<releaseVersion>',
      );
    }
    return FirmwareReleaseTag._(
      value: value,
      family: family,
      channel: channel,
      releaseVersion: FirmwareReleaseVersion.parse(match.group(3)!),
    );
  }

  bool get isPrerelease => channel.isPrerelease;

  String get archiveFileName => 'firmware-$value.zip';

  String get descriptorFileName => 'firmware-$value.json';

  @override
  String toString() => value;

  @override
  bool operator ==(Object other) =>
      other is FirmwareReleaseTag &&
      value == other.value &&
      family == other.family &&
      channel == other.channel &&
      releaseVersion == other.releaseVersion;

  @override
  int get hashCode => Object.hash(value, family, channel, releaseVersion);
}

/// Family and image-format specific validation seam.
///
/// The shared model never interprets a header, readback block or restriction
/// code on its own: a profile must state what it can validate, and an artifact
/// whose family and format have no profile is rejected. No profile ships from
/// this library, so family formats stay closed until one is supplied with
/// evidence.
abstract interface class FirmwareImageFormatProfile {
  FirmwareReleaseFamily get family;

  String get imageFormat;

  /// Rejects header shapes this format does not publish, throwing
  /// [FirmwareReleaseRejection.invalidHeaderExpectation].
  void validateHeaderExpectation(Map<String, Object?> header);

  /// Rejects readback metadata this format does not publish, throwing
  /// [FirmwareReleaseRejection.invalidSourceReadback]. [commit] is the declared
  /// full source commit the readback is derived from.
  void validateSourceReadback(
    Map<String, Object?>? readback, {
    required String commit,
  });

  /// Rejects restriction codes this format has no evidence for, throwing
  /// [FirmwareReleaseRejection.invalidCompatibilityRestrictions]. Null means
  /// the artifact states no compatibility block at all.
  void validateCompatibilityRestrictions(
    List<FirmwareCompatibilityRestriction>? restrictions,
  );
}

/// One compatibility restriction the producer states, with a user-facing reason.
final class FirmwareCompatibilityRestriction {
  const FirmwareCompatibilityRestriction._({
    required this.code,
    required this.reason,
  });

  final String code;
  final String reason;

  static const Set<String> _keys = {'code', 'reason'};

  static final RegExp _codePattern = RegExp(r'^[a-z][a-z0-9_]*$');

  static FirmwareCompatibilityRestriction _validated(_Fields fields) {
    final code = fields.string('code');
    if (!_codePattern.hasMatch(code)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidCompatibilityRestrictions,
        '${fields.path}.code must be a lowercase identifier, got "$code"',
      );
    }
    final reason = fields.string('reason');
    if (reason.trim().isEmpty) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidCompatibilityRestrictions,
        '${fields.path}.reason must be non-empty',
      );
    }
    return FirmwareCompatibilityRestriction._(code: code, reason: reason);
  }
}

/// Provenance of the image bytes: the full source repository and commit, plus
/// the producer's format-specific readback metadata.
final class FirmwareReleaseSource {
  const FirmwareReleaseSource._({
    required this.repository,
    required this.commit,
    required this.readback,
  });

  final String repository;

  /// The full Git commit the image was built from, never a package digest.
  final String commit;

  /// Readback metadata published by the producing build. Its shape is format
  /// specific and is only ever validated by [FirmwareImageFormatProfile].
  final Map<String, Object?>? readback;

  static const Set<String> _keys = {'repository', 'commit', 'readback'};

  static final RegExp _repositoryPattern = RegExp(
    r'^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$',
  );

  static final RegExp _commitPattern = RegExp(r'^[0-9a-f]{40}$');

  static FirmwareReleaseSource _validated(_Fields fields) {
    final repository = fields.string('repository');
    if (!_repositoryPattern.hasMatch(repository)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidSourceRepository,
        '${fields.path}.repository must be a full "owner/repo" repository, '
        'got "$repository"',
      );
    }
    final commit = fields.string('commit');
    if (!_commitPattern.hasMatch(commit)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidSourceCommit,
        '${fields.path}.commit must be a full 40-character lowercase commit, '
        'got "$commit"',
      );
    }
    return FirmwareReleaseSource._(
      repository: repository,
      commit: commit,
      readback: fields.optionalMap('readback'),
    );
  }
}

/// The single normal application image described by a release manifest.
final class FirmwareReleaseArtifact {
  FirmwareReleaseArtifact._(this._fields);

  final _Fields _fields;

  static const Set<String> _keys = {
    'id',
    'machineFamily',
    'channel',
    'supportedModels',
    'build',
    'versionLabel',
    'imageFormat',
    'imageVariant',
    'imagePath',
    'byteLength',
    'sha256',
    'releaseNotes',
    'source',
    'header',
    'compatibility',
  };

  late final String id = _fields.string('id');
  late final FirmwareReleaseFamily machineFamily =
      FirmwareReleaseFamily.tryParse(_fields.string('machineFamily'))!;
  late final FirmwareReleaseChannel channel = FirmwareReleaseChannel.tryParse(
    _fields.string('channel'),
  )!;
  late final Set<String> supportedModels = Set<String>.unmodifiable(
    _fields.list('supportedModels').cast<String>(),
  );
  late final int build = _fields.integer('build');
  late final String versionLabel = _fields.string('versionLabel');
  late final String imageFormat = _fields.string('imageFormat');
  late final FirmwareReleaseImageVariant imageVariant =
      FirmwareReleaseImageVariant.tryParse(_fields.string('imageVariant'))!;
  late final String imagePath = _fields.string('imagePath');
  late final int byteLength = _fields.integer('byteLength');
  late final String sha256 = _fields.string('sha256');
  late final String releaseNotes = _fields.string('releaseNotes');
  late final Map<String, Object?> header = _fields.map('header');
  late final FirmwareReleaseSource source = FirmwareReleaseSource._validated(
    _fields.object('source', FirmwareReleaseSource._keys),
  );

  /// Restrictions the producer states for this artifact, or null when it states
  /// no compatibility block.
  late final List<FirmwareCompatibilityRestriction>? compatibilityRestrictions =
      _restrictions(_fields);

  static FirmwareReleaseArtifact _validated(
    _Fields fields,
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles,
  ) {
    final id = fields.string('id');
    if (id.trim().isEmpty) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidArtifactId,
        '${fields.path}.id must be non-empty',
      );
    }
    final machineFamily = _family(
      fields.string('machineFamily'),
      '${fields.path}.machineFamily',
    );
    _channel(fields.string('channel'), '${fields.path}.channel');
    _requireFamilyModels(fields, machineFamily);
    _requirePositive(
      fields,
      'build',
      FirmwareReleaseRejection.invalidNumericMetadata,
    );
    _requirePositive(
      fields,
      'byteLength',
      FirmwareReleaseRejection.invalidNumericMetadata,
    );
    if (fields.string('versionLabel').trim().isEmpty) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidVersionLabel,
        '${fields.path}.versionLabel must be non-empty',
      );
    }
    final imageFormat = fields.string('imageFormat');
    final imageVariant = fields.string('imageVariant');
    if (FirmwareReleaseImageVariant.tryParse(imageVariant) == null) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.unsupportedImageVariant,
        '${fields.path}.imageVariant "$imageVariant" is not a supported '
        'variant',
      );
    }
    _requireImagePath(fields.string('imagePath'), '${fields.path}.imagePath');
    _requireSha256(
      fields.string('sha256'),
      '${fields.path}.sha256',
      FirmwareReleaseRejection.invalidImageDigest,
    );
    fields.string('releaseNotes');
    final source = FirmwareReleaseSource._validated(
      fields.object('source', FirmwareReleaseSource._keys),
    );
    final profile = _profileFor(
      imageFormatProfiles,
      machineFamily,
      imageFormat,
      fields.path,
    );
    profile.validateHeaderExpectation(fields.map('header'));
    profile.validateSourceReadback(source.readback, commit: source.commit);
    profile.validateCompatibilityRestrictions(_restrictions(fields));
    return FirmwareReleaseArtifact._(fields);
  }
}

/// The release manifest embedded at the root of a firmware archive.
final class FirmwareReleaseManifest {
  const FirmwareReleaseManifest._(
    this.schemaVersion,
    this.artifacts,
    this._json,
  );

  final int schemaVersion;
  final List<FirmwareReleaseArtifact> artifacts;
  final Map<String, Object?> _json;

  FirmwareReleaseArtifact get artifact => artifacts.single;

  static const Set<String> _keys = {'schemaVersion', 'artifacts'};

  static FirmwareReleaseManifest parse(
    String source, {
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles = const [],
  }) => fromJson(
    _decodeJsonObject(source, 'manifest'),
    imageFormatProfiles: imageFormatProfiles,
  );

  static FirmwareReleaseManifest fromJson(
    Map<String, Object?> json, {
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles = const [],
  }) {
    final fields = _Fields.of(json, 'manifest', _keys);
    final schemaVersion = fields.integer('schemaVersion');
    if (schemaVersion != firmwareReleaseManifestSchemaVersion) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.unsupportedManifestSchemaVersion,
        'manifest schemaVersion $schemaVersion is not supported '
        '(supported: $firmwareReleaseManifestSchemaVersion)',
      );
    }
    final entries = fields.objects('artifacts', FirmwareReleaseArtifact._keys);
    if (entries.length != 1) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.manifestArtifactCount,
        'manifest must declare exactly one application image, '
        'found ${entries.length}',
      );
    }
    return FirmwareReleaseManifest._(
      schemaVersion,
      List<FirmwareReleaseArtifact>.unmodifiable([
        for (final entry in entries)
          FirmwareReleaseArtifact._validated(entry, imageFormatProfiles),
      ]),
      fields.json,
    );
  }

  /// Semantic JSON equality of the complete parsed manifest: object key order is
  /// irrelevant, array order is significant.
  bool isSemanticallyEqualTo(FirmwareReleaseManifest other) =>
      const DeepCollectionEquality().equals(_json, other._json);

  void verifyEquals(FirmwareReleaseManifest other) {
    if (!isSemanticallyEqualTo(other)) {
      throw const FirmwareReleaseFormatException(
        FirmwareReleaseRejection.manifestMismatch,
        'descriptor manifest does not match the archive manifest',
      );
    }
  }
}

/// The external descriptor published beside a firmware archive.
final class FirmwareReleaseDescriptor {
  const FirmwareReleaseDescriptor._({
    required this.schemaVersion,
    required this.tag,
    required this.archive,
    required this.manifest,
  });

  final int schemaVersion;
  final FirmwareReleaseTag tag;
  final FirmwareReleaseArchive archive;
  final FirmwareReleaseManifest manifest;

  String get releaseTag => tag.value;

  FirmwareReleaseFamily get machineFamily => tag.family;

  FirmwareReleaseChannel get channel => tag.channel;

  FirmwareReleaseVersion get releaseVersion => tag.releaseVersion;

  static const Set<String> _keys = {
    'schemaVersion',
    'releaseTag',
    'machineFamily',
    'channel',
    'releaseVersion',
    'archive',
    'manifest',
  };

  static FirmwareReleaseDescriptor parse(
    String source, {
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles = const [],
  }) => fromJson(
    _decodeJsonObject(source, 'descriptor'),
    imageFormatProfiles: imageFormatProfiles,
  );

  static FirmwareReleaseDescriptor fromJson(
    Map<String, Object?> json, {
    Iterable<FirmwareImageFormatProfile> imageFormatProfiles = const [],
  }) {
    final fields = _Fields.of(json, 'descriptor', _keys);
    final schemaVersion = fields.integer('schemaVersion');
    if (schemaVersion != firmwareReleaseDescriptorSchemaVersion) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.unsupportedDescriptorSchemaVersion,
        'descriptor schemaVersion $schemaVersion is not supported '
        '(supported: $firmwareReleaseDescriptorSchemaVersion)',
      );
    }
    final tag = FirmwareReleaseTag.parse(fields.string('releaseTag'));
    final machineFamily = _family(
      fields.string('machineFamily'),
      'descriptor.machineFamily',
    );
    if (machineFamily != tag.family) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.machineFamilyTagMismatch,
        'descriptor machineFamily "${machineFamily.wireName}" does not match '
        'tag "${tag.value}"',
      );
    }
    final channel = _channel(fields.string('channel'), 'descriptor.channel');
    if (channel != tag.channel) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.channelTagMismatch,
        'descriptor channel "${channel.wireName}" does not match '
        'tag "${tag.value}"',
      );
    }
    final releaseVersion = FirmwareReleaseVersion.parse(
      fields.string('releaseVersion'),
    );
    if (releaseVersion != tag.releaseVersion) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.releaseVersionTagMismatch,
        'descriptor releaseVersion "$releaseVersion" does not match '
        'tag "${tag.value}"',
      );
    }
    final archive = FirmwareReleaseArchive._validated(
      fields.object('archive', FirmwareReleaseArchive._keys),
      expectedFileName: tag.archiveFileName,
    );
    final manifest = FirmwareReleaseManifest.fromJson(
      fields.map('manifest'),
      imageFormatProfiles: imageFormatProfiles,
    );
    if (manifest.artifact.machineFamily != machineFamily) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.artifactFamilyMismatch,
        'manifest artifact family '
        '"${manifest.artifact.machineFamily.wireName}" does not match '
        'descriptor family "${machineFamily.wireName}"',
      );
    }
    if (manifest.artifact.channel != channel) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.artifactChannelMismatch,
        'manifest artifact channel "${manifest.artifact.channel.wireName}" '
        'does not match descriptor channel "${channel.wireName}"',
      );
    }
    return FirmwareReleaseDescriptor._(
      schemaVersion: schemaVersion,
      tag: tag,
      archive: archive,
      manifest: manifest,
    );
  }

  /// Verifies that this descriptor describes the release the caller selected
  /// from the release listing, with exactly the archive and descriptor assets.
  void verifySelectedRelease({
    required String releaseTag,
    required bool isPrerelease,
    required Iterable<String> assetNames,
  }) {
    if (FirmwareReleaseTag.parse(releaseTag) != tag) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.selectedReleaseMismatch,
        'descriptor release "${tag.value}" is not the selected release '
        '"$releaseTag"',
      );
    }
    if (isPrerelease != channel.isPrerelease) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.prereleaseFlagMismatch,
        'release prerelease flag $isPrerelease does not match channel '
        '"${channel.wireName}" in tag "${tag.value}"',
      );
    }
    verifyAssetNames(assetNames);
  }

  /// Verifies that the release lists exactly the archive and descriptor assets.
  void verifyAssetNames(Iterable<String> assetNames) {
    final seen = <String>{};
    for (final name in assetNames) {
      if (!seen.add(name)) {
        throw FirmwareReleaseFormatException(
          FirmwareReleaseRejection.duplicateAssetName,
          'release lists asset "$name" more than once',
        );
      }
      if (name != tag.archiveFileName && name != tag.descriptorFileName) {
        throw FirmwareReleaseFormatException(
          FirmwareReleaseRejection.unexpectedAssetName,
          'release lists unexpected asset "$name"; expected exactly '
          '"${tag.archiveFileName}" and "${tag.descriptorFileName}"',
        );
      }
    }
    for (final expected in [tag.archiveFileName, tag.descriptorFileName]) {
      if (!seen.contains(expected)) {
        throw FirmwareReleaseFormatException(
          FirmwareReleaseRejection.missingAssetName,
          'release is missing required asset "$expected"',
        );
      }
    }
  }
}

/// The archive a descriptor points at.
final class FirmwareReleaseArchive {
  const FirmwareReleaseArchive._({
    required this.fileName,
    required this.byteLength,
    required this.sha256,
  });

  final String fileName;
  final int byteLength;
  final String sha256;

  static const Set<String> _keys = {'fileName', 'byteLength', 'sha256'};

  static FirmwareReleaseArchive _validated(
    _Fields fields, {
    required String expectedFileName,
  }) {
    final fileName = fields.string('fileName');
    if (fileName != expectedFileName) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.archiveFileNameMismatch,
        '${fields.path}.fileName "$fileName" does not match the tag-derived '
        '"$expectedFileName"',
      );
    }
    _requirePositive(
      fields,
      'byteLength',
      FirmwareReleaseRejection.invalidArchiveByteLength,
    );
    final sha256 = fields.string('sha256');
    _requireSha256(
      sha256,
      '${fields.path}.sha256',
      FirmwareReleaseRejection.invalidArchiveSha256,
    );
    return FirmwareReleaseArchive._(
      fileName: fileName,
      byteLength: fields.integer('byteLength'),
      sha256: sha256,
    );
  }
}

FirmwareImageFormatProfile _profileFor(
  Iterable<FirmwareImageFormatProfile> profiles,
  FirmwareReleaseFamily family,
  String imageFormat,
  String fieldPath,
) {
  for (final profile in profiles) {
    if (profile.family == family && profile.imageFormat == imageFormat) {
      return profile;
    }
  }
  throw FirmwareReleaseFormatException(
    FirmwareReleaseRejection.unsupportedImageFormat,
    '$fieldPath.imageFormat "$imageFormat" is not supported for family '
    '"${family.wireName}" (no registered format profile)',
  );
}

List<FirmwareCompatibilityRestriction>? _restrictions(_Fields fields) {
  final compatibility = fields.optionalObject(
    'compatibility',
    _compatibilityKeys,
  );
  if (compatibility == null) return null;
  final restrictions = [
    for (final entry in compatibility.objects(
      'restrictions',
      FirmwareCompatibilityRestriction._keys,
    ))
      FirmwareCompatibilityRestriction._validated(entry),
  ];
  final codes = <String>{};
  for (final restriction in restrictions) {
    if (!codes.add(restriction.code)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidCompatibilityRestrictions,
        '${compatibility.path} lists restriction "${restriction.code}" more '
        'than once',
      );
    }
  }
  return List<FirmwareCompatibilityRestriction>.unmodifiable(restrictions);
}

Set<String> _modelsFor(FirmwareReleaseFamily family) {
  final models = <String>{};
  for (final model in DecentMachineModel.values) {
    if (model == DecentMachineModel.Unknown) continue;
    final isBengle = model == DecentMachineModel.Bengle;
    if (isBengle == (family == FirmwareReleaseFamily.bengle)) {
      models.add(model.name);
    }
  }
  return models;
}

void _requireFamilyModels(_Fields fields, FirmwareReleaseFamily family) {
  final entries = fields.list('supportedModels');
  if (entries.isEmpty) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidSupportedModels,
      '${fields.path}.supportedModels must list at least one model',
    );
  }
  final allowed = _modelsFor(family);
  final seen = <String>{};
  for (final entry in entries) {
    if (entry is! String) {
      throw _invalidType(
        '${fields.path}.supportedModels entries must be strings',
        entry,
      );
    }
    if (!allowed.contains(entry)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidSupportedModels,
        '${fields.path}.supportedModels "$entry" is not a '
        '"${family.wireName}" model',
      );
    }
    if (!seen.add(entry)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidSupportedModels,
        '${fields.path}.supportedModels lists "$entry" more than once',
      );
    }
  }
}

void _requireImagePath(String path, String fieldPath) {
  if (_hasControlCodePoint(path)) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidImagePath,
      '$fieldPath must not contain control code points',
    );
  }
  if (path.startsWith('/')) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidImagePath,
      '$fieldPath must be relative, got "$path"',
    );
  }
  if (path.contains(r'\') || path.contains(':')) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidImagePath,
      '$fieldPath must be a plain "/"-separated relative path, got "$path"',
    );
  }
  final segments = path.split('/');
  if (segments.length < 2 || segments.first != 'images') {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidImagePath,
      '$fieldPath must be a relative path under images/, got "$path"',
    );
  }
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.invalidImagePath,
        '$fieldPath has an unsafe path segment in "$path"',
      );
    }
  }
}

bool _hasControlCodePoint(String value) {
  for (final codeUnit in value.codeUnits) {
    if (codeUnit < 0x20 || (codeUnit >= 0x7f && codeUnit <= 0x9f)) return true;
  }
  return false;
}

void _requirePositive(
  _Fields fields,
  String key,
  FirmwareReleaseRejection reason,
) {
  final value = fields.integer(key);
  if (value <= 0) {
    throw FirmwareReleaseFormatException(
      reason,
      '${fields.path}.$key must be positive, got $value',
    );
  }
}

void _requireSha256(
  String digest,
  String fieldPath,
  FirmwareReleaseRejection reason,
) {
  if (!_sha256Pattern.hasMatch(digest)) {
    throw FirmwareReleaseFormatException(
      reason,
      '$fieldPath must be 64 lowercase hex characters, got "$digest"',
    );
  }
}

FirmwareReleaseFamily _family(String wireName, String fieldPath) {
  final family = FirmwareReleaseFamily.tryParse(wireName);
  if (family == null) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.unknownMachineFamily,
      '$fieldPath "$wireName" is not a supported machine family',
    );
  }
  return family;
}

FirmwareReleaseChannel _channel(String wireName, String fieldPath) {
  final channel = FirmwareReleaseChannel.tryParse(wireName);
  if (channel == null) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.unknownChannel,
      '$fieldPath "$wireName" is not a supported channel',
    );
  }
  return channel;
}

Map<String, Object?> _decodeJsonObject(String source, String path) {
  final Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException catch (error) {
    throw FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidFieldType,
      '$path is not valid JSON: ${error.message}',
    );
  }
  if (decoded is! Map<String, Object?>) {
    throw _invalidType('$path must be an object', decoded);
  }
  return decoded;
}

/// A validated JSON object with shared typed field access. Key order is
/// preserved and array order is retained so parsed manifests compare as JSON.
final class _Fields {
  _Fields._(this.path, this.json);

  factory _Fields.of(Object? value, String path, Set<String> allowedKeys) {
    if (value is! Map) {
      throw _invalidType('$path must be an object', value);
    }
    final object = _freezeObject(value, path);
    for (final key in object.keys) {
      if (!allowedKeys.contains(key)) {
        throw FirmwareReleaseFormatException(
          FirmwareReleaseRejection.unknownField,
          '$path has unsupported field "$key"',
        );
      }
    }
    return _Fields._(path, object);
  }

  final String path;
  final Map<String, Object?> json;

  bool has(String key) => json.containsKey(key);

  String string(String key) {
    final value = _required(key);
    if (value is! String) {
      throw _invalidType('$path.$key must be a string', value);
    }
    return value;
  }

  int integer(String key) {
    final value = _required(key);
    if (value is! int) {
      throw _invalidType('$path.$key must be an integer', value);
    }
    return value;
  }

  List<Object?> list(String key) {
    final value = _required(key);
    if (value is! List<Object?>) {
      throw _invalidType('$path.$key must be a list', value);
    }
    return value;
  }

  Map<String, Object?> map(String key) {
    final value = _required(key);
    if (value is! Map<String, Object?>) {
      throw _invalidType('$path.$key must be an object', value);
    }
    return value;
  }

  Map<String, Object?>? optionalMap(String key) => has(key) ? map(key) : null;

  _Fields object(String key, Set<String> allowedKeys) =>
      _Fields.of(_required(key), '$path.$key', allowedKeys);

  _Fields? optionalObject(String key, Set<String> allowedKeys) =>
      has(key) ? object(key, allowedKeys) : null;

  List<_Fields> objects(String key, Set<String> allowedKeys) {
    final entries = list(key);
    return [
      for (var index = 0; index < entries.length; index++)
        _Fields.of(entries[index], '$path.$key[$index]', allowedKeys),
    ];
  }

  Object? _required(String key) {
    if (!json.containsKey(key)) {
      throw FirmwareReleaseFormatException(
        FirmwareReleaseRejection.missingField,
        '$path.$key is required',
      );
    }
    return json[key];
  }
}

Object? _freezeValue(Object? value, String path) {
  if (value is Map) return _freezeObject(value, path);
  if (value is List) {
    return List<Object?>.unmodifiable([
      for (var index = 0; index < value.length; index++)
        _freezeValue(value[index], '$path[$index]'),
    ]);
  }
  return value;
}

Map<String, Object?> _freezeObject(Map<Object?, Object?> value, String path) {
  final object = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw _invalidType('$path keys must be strings', key);
    }
    object[key] = _freezeValue(entry.value, '$path.$key');
  }
  return Map<String, Object?>.unmodifiable(object);
}

FirmwareReleaseFormatException _invalidType(String message, Object? value) =>
    FirmwareReleaseFormatException(
      FirmwareReleaseRejection.invalidFieldType,
      '$message, got ${value.runtimeType}',
    );
