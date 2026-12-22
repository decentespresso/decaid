part of 'webui_storage.dart';

const String _installationIdReservationsFileName =
    '.installation_id_reservations.json';
const int _installationIdReservationsVersion = 1;
const int _maxInstallationReservationSourceBytes = 4096;
const int _maxInstallationIdPrefixLength = 48;
const String _installationReservationDigestPrefix = 'sha256:';

String _boundedInstallationReservationSourceKey(String sourceKey) {
  if (sourceKey.length <= _maxInstallationReservationSourceBytes) {
    return sourceKey;
  }
  final digest = sha256.convert(utf8.encode(sourceKey)).toString();
  return '$_installationReservationDigestPrefix$digest';
}

final class _InstallationIdReservation {
  _InstallationIdReservation({
    required this.manifestId,
    String? sourceKey,
    this.local = false,
  }) : sourceKey = sourceKey == null
           ? null
           : _boundedInstallationReservationSourceKey(sourceKey);

  final String manifestId;
  final String? sourceKey;
  final bool local;

  bool matchesSource(_SkinDistributionSource source) =>
      !local && matchesSourceKey(source.key);

  bool matchesSourceKey(String key) =>
      !local && sourceKey == _boundedInstallationReservationSourceKey(key);

  Map<String, Object?> toJson() => {
    'manifestId': manifestId,
    if (sourceKey != null) 'sourceKey': sourceKey,
    if (local) 'local': true,
  };

  static _InstallationIdReservation fromJson(Object? value) {
    final map = _transactionMap(value, 'installation reservation');
    final manifestId = map['manifestId'];
    final sourceKey = map['sourceKey'];
    final local = map['local'] ?? false;
    if (manifestId is! String || !isManagedSkinIdentifier(manifestId)) {
      throw const FormatException('Invalid installation reservation manifest');
    }
    if (local is! bool) {
      throw const FormatException('Invalid installation reservation owner');
    }
    if (local) {
      if (sourceKey != null) {
        throw const FormatException(
          'Local installation reservation cannot name a source',
        );
      }
    } else {
      if (sourceKey is! String ||
          sourceKey.isEmpty ||
          sourceKey.length > _maxInstallationReservationSourceBytes ||
          sourceKey.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
        throw const FormatException('Invalid installation reservation source');
      }
    }
    if (map.keys.any(
      (key) => key != 'manifestId' && key != 'sourceKey' && key != 'local',
    )) {
      throw const FormatException('Unexpected installation reservation fields');
    }
    return _InstallationIdReservation(
      manifestId: manifestId,
      sourceKey: sourceKey as String?,
      local: local,
    );
  }
}

Map<String, _InstallationIdReservation> _decodeInstallationIdReservations(
  String contents,
) {
  final dynamic decoded;
  try {
    decoded = jsonDecode(contents);
  } catch (_) {
    throw const FormatException('Installation reservations are not valid JSON');
  }
  final map = _transactionMap(decoded, 'installation reservations');
  if (map['version'] != _installationIdReservationsVersion) {
    throw const FormatException('Unsupported installation reservation version');
  }
  if (map.keys.any((key) => key != 'version' && key != 'reservations')) {
    throw const FormatException('Unexpected installation reservation fields');
  }
  final reservationsRaw = _transactionMap(
    map['reservations'],
    'installation reservations',
  );
  final reservations = <String, _InstallationIdReservation>{};
  for (final entry in reservationsRaw.entries) {
    if (!isManagedSkinIdentifier(entry.key)) {
      throw const FormatException('Invalid reserved installation id');
    }
    reservations[entry.key] = _InstallationIdReservation.fromJson(entry.value);
  }
  return reservations;
}

String _encodeInstallationIdReservations(
  Map<String, _InstallationIdReservation> reservations,
) {
  final sorted = reservations.keys.toList()..sort();
  return const JsonEncoder.withIndent('  ').convert({
    'version': _installationIdReservationsVersion,
    'reservations': {
      for (final skinId in sorted) skinId: reservations[skinId]!.toJson(),
    },
  });
}

String _installationIdPrefix(String manifestId) {
  final buffer = StringBuffer();
  var length = 0;
  for (final rune in manifestId.runes) {
    final character = String.fromCharCode(rune);
    if (length + character.length > _maxInstallationIdPrefixLength) break;
    buffer.write(character);
    length += character.length;
  }
  final prefix = buffer.toString();
  return prefix.isEmpty ? 'skin' : prefix;
}

String _sourceQualifiedInstallationId(
  String manifestId,
  _SkinDistributionSource source,
) {
  final digest = sha256.convert(
    utf8.encode(jsonEncode([source.key, manifestId])),
  );
  return '${_installationIdPrefix(manifestId)}--${digest.toString().substring(0, 16)}';
}

final class _SourceBinding {
  const _SourceBinding({
    required this.installationId,
    required this.manifestId,
  });

  final String installationId;
  final String manifestId;
}

final class _RemoteSourceResolution {
  const _RemoteSourceResolution({
    this.existingInstallationId,
    this.existingManifestId,
    this.preferredInstallationId,
    this.expectedManifestId,
    this.mustStillExist = false,
    this.adoptInstallationId,
    this.adoptManifestId,
  });

  final String? existingInstallationId;
  final String? existingManifestId;
  final String? preferredInstallationId;
  final String? expectedManifestId;
  final bool mustStillExist;
  final String? adoptInstallationId;
  final String? adoptManifestId;

  String? get cacheMetadataId =>
      existingInstallationId ?? preferredInstallationId;
}

final class _InstallPlan {
  const _InstallPlan({
    required this.skinId,
    required this.destinationName,
    required this.manifestId,
    this.localIdentity = false,
  }) : skip = false;

  const _InstallPlan.skip(this.skinId, this.manifestId)
    : destinationName = skinId,
      skip = true,
      localIdentity = false;

  final String skinId;
  final String destinationName;
  final String manifestId;
  final bool skip;
  final bool localIdentity;
}

String _redactedUrlForLog(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme) return value;
  if (uri.scheme != 'http' && uri.scheme != 'https') return value;
  final authority = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  final path = uri.path;
  final suffix = uri.hasQuery || uri.hasFragment ? '?...' : '';
  return '${uri.scheme}://$authority$path$suffix';
}
