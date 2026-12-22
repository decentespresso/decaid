part of 'webui_storage.dart';

const String _installTransactionJournalFileName = 'transaction.json';
const int _installTransactionJournalVersion = 1;
const int _maxInstallTransactionJournalBytes = 8 * 1024 * 1024;
const int _maxPublicationMarkerSnapshotBytes = 4096;
const String _skinMetadataFileName = '.rea_metadata.json';
const String _remoteBundledRegistryFileName = '.remote_bundled_registry.json';
const String _assetSeededRegistryFileName = '.bundled_asset_registry.json';
const List<String> _durableMetadataFileNames = [
  _skinMetadataFileName,
  _remoteBundledRegistryFileName,
  _assetSeededRegistryFileName,
  _detachedRecoveryFileName,
  _installationIdReservationsFileName,
];
const Set<String> _legacyDurableMetadataFileNames = {
  _skinMetadataFileName,
  _remoteBundledRegistryFileName,
  _assetSeededRegistryFileName,
  _detachedRecoveryFileName,
};

final RegExp _transactionChildNamePattern = RegExp(r'^[A-Za-z0-9._-]+$');
final RegExp _transactionDigestPattern = RegExp(r'^[0-9a-f]{64}$');

final class _WebUIStorageStateSnapshot {
  _WebUIStorageStateSnapshot({
    required this.skinMetadata,
    required this.installationIdReservations,
    required this.remoteBundledSkinIds,
    required this.assetSeededSkinIds,
    required this.assetBundledProbeMisses,
    required this.detachedRecoveryFingerprints,
    required this.installedSkins,
    required this.skinPaths,
  });

  final Map<String, WebUIReaMetadata> skinMetadata;
  final Map<String, _InstallationIdReservation> installationIdReservations;
  final Set<String> remoteBundledSkinIds;
  final Set<String> assetSeededSkinIds;
  final Set<String> assetBundledProbeMisses;
  final Map<String, String> detachedRecoveryFingerprints;
  final Map<String, WebUISkin> installedSkins;
  final Map<String, List<String>> skinPaths;
}

final class _PublicationMarkerSnapshot {
  const _PublicationMarkerSnapshot.absent() : state = 'absent', bytes = null;

  const _PublicationMarkerSnapshot.other() : state = 'other', bytes = null;

  const _PublicationMarkerSnapshot.file(this.bytes) : state = 'file';

  final String state;
  final List<int>? bytes;

  Map<String, Object?> toJson() => {
    'state': state,
    if (bytes != null) 'bytesBase64': base64Encode(bytes!),
  };

  static _PublicationMarkerSnapshot fromJson(Object? value) {
    final map = _transactionMap(value, 'publicationMarker');
    final state = map['state'];
    if (state == 'absent') {
      _requireExactKeys(map, const {'state'}, 'publicationMarker');
      return const _PublicationMarkerSnapshot.absent();
    }
    if (state == 'other') {
      _requireExactKeys(map, const {'state'}, 'publicationMarker');
      return const _PublicationMarkerSnapshot.other();
    }
    if (state == 'file') {
      _requireExactKeys(map, const {
        'state',
        'bytesBase64',
      }, 'publicationMarker');
      final encoded = map['bytesBase64'];
      if (encoded is! String) {
        throw const FormatException('Invalid publication marker snapshot');
      }
      final List<int> bytes;
      try {
        bytes = base64Decode(encoded);
      } on FormatException {
        throw const FormatException('Invalid publication marker snapshot');
      }
      if (bytes.length > _maxPublicationMarkerSnapshotBytes) {
        throw const FormatException('Publication marker snapshot is too large');
      }
      return _PublicationMarkerSnapshot.file(bytes);
    }
    throw const FormatException('Invalid publication marker snapshot state');
  }
}

final class _InstallationTransactionJournal {
  const _InstallationTransactionJournal({
    required this.operation,
    required this.skinId,
    this.destinationName,
    required this.committed,
    required this.selectionBefore,
    required this.candidateName,
    required this.previousName,
    required this.removedName,
    required this.hadDestination,
    required this.candidateDigest,
    required this.metadataFiles,
    required this.publicationMarker,
  });

  final String operation;
  final String skinId;
  final String? destinationName;
  final bool committed;
  final String selectionBefore;
  final String? candidateName;
  final String? previousName;
  final String? removedName;
  final bool hadDestination;
  final String? candidateDigest;
  final Map<String, String?> metadataFiles;
  final _PublicationMarkerSnapshot? publicationMarker;

  bool get isInstall => operation == 'install';

  bool get isRemove => operation == 'remove';

  _InstallationTransactionJournal asCommitted() =>
      _InstallationTransactionJournal(
        operation: operation,
        skinId: skinId,
        destinationName: destinationName,
        committed: true,
        selectionBefore: selectionBefore,
        candidateName: candidateName,
        previousName: previousName,
        removedName: removedName,
        hadDestination: hadDestination,
        candidateDigest: candidateDigest,
        metadataFiles: metadataFiles,
        publicationMarker: publicationMarker,
      );

  Map<String, Object?> toJson() => {
    'version': _installTransactionJournalVersion,
    'operation': operation,
    'skinId': skinId,
    if (destinationName != null) 'destinationName': destinationName,
    'committed': committed,
    'selectionBefore': selectionBefore,
    'candidateName': candidateName,
    'previousName': previousName,
    'removedName': removedName,
    'hadDestination': hadDestination,
    'candidateDigest': candidateDigest,
    'metadataFiles': metadataFiles,
    'publicationMarker': publicationMarker?.toJson(),
  };

  static _InstallationTransactionJournal fromJson(Map<String, dynamic> map) {
    const requiredKeys = {
      'version',
      'operation',
      'skinId',
      'committed',
      'selectionBefore',
      'candidateName',
      'previousName',
      'removedName',
      'hadDestination',
      'candidateDigest',
      'metadataFiles',
      'publicationMarker',
    };
    if (!requiredKeys.every(map.containsKey) ||
        !map.keys.every(
          (key) => requiredKeys.contains(key) || key == 'destinationName',
        )) {
      throw const FormatException('Unexpected installation journal fields');
    }
    final destinationRaw = map['destinationName'];
    String? destinationName;
    if (destinationRaw != null) {
      if (destinationRaw is! String ||
          !isSafePathComponent(destinationRaw) ||
          !isManagedSkinIdentifier(destinationRaw)) {
        throw const FormatException('Invalid installation journal destination');
      }
      destinationName = destinationRaw;
    }
    if (map['version'] != _installTransactionJournalVersion) {
      throw const FormatException('Unsupported installation journal version');
    }
    final operation = map['operation'];
    if (operation != 'install' && operation != 'remove') {
      throw const FormatException('Invalid installation journal operation');
    }
    final skinId = map['skinId'];
    if (skinId is! String || !isManagedSkinIdentifier(skinId)) {
      throw const FormatException('Invalid installation journal skin id');
    }
    final committed = map['committed'];
    if (committed is! bool) {
      throw const FormatException('Invalid installation journal commit flag');
    }
    final selectionBefore = map['selectionBefore'];
    if (selectionBefore is! String ||
        selectionBefore.isEmpty ||
        selectionBefore.length > 256 ||
        selectionBefore.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
      throw const FormatException('Invalid installation journal selection');
    }
    final candidateName = _optionalChildName(
      map['candidateName'],
      'candidate_',
      'candidateName',
    );
    final previousName = _optionalChildName(
      map['previousName'],
      'previous_',
      'previousName',
    );
    final removedName = _optionalChildName(
      map['removedName'],
      'removed_',
      'removedName',
    );
    final hadDestination = map['hadDestination'];
    if (hadDestination is! bool) {
      throw const FormatException('Invalid installation journal destination');
    }
    final candidateDigest = map['candidateDigest'];
    if (operation == 'install') {
      if (candidateName == null ||
          previousName == null && hadDestination ||
          !hadDestination && previousName != null ||
          removedName != null) {
        throw const FormatException('Invalid installation journal swap layout');
      }
      if (candidateDigest is! String ||
          !_transactionDigestPattern.hasMatch(candidateDigest)) {
        throw const FormatException('Invalid installation journal candidate');
      }
    } else {
      if (removedName == null ||
          candidateName != null ||
          previousName != null ||
          candidateDigest != null) {
        throw const FormatException('Invalid removal journal layout');
      }
    }

    final metadataRaw = _transactionMap(map['metadataFiles'], 'metadataFiles');
    final metadataKeys = metadataRaw.keys.toSet();
    bool matchesMetadataKeys(Set<String> expected) =>
        metadataKeys.length == expected.length &&
        metadataKeys.every(expected.contains);
    if (!matchesMetadataKeys(_durableMetadataFileNames.toSet()) &&
        !matchesMetadataKeys(_legacyDurableMetadataFileNames)) {
      throw const FormatException(
        'Unexpected installation journal metadataFiles',
      );
    }
    final metadataFiles = <String, String?>{};
    for (final name in _durableMetadataFileNames) {
      if (!metadataRaw.containsKey(name)) {
        metadataFiles[name] = null;
        continue;
      }
      final contents = metadataRaw[name];
      if (contents != null && contents is! String) {
        throw FormatException('Invalid journal snapshot for $name');
      }
      final text = contents as String?;
      if (text != null) {
        _validateDurableMetadataSnapshot(name, text);
      }
      metadataFiles[name] = text;
    }

    final markerRaw = map['publicationMarker'];
    final publicationMarker = markerRaw == null
        ? null
        : _PublicationMarkerSnapshot.fromJson(markerRaw);
    if (operation == 'remove' && publicationMarker == null) {
      throw const FormatException(
        'Removal journal is missing publication marker snapshot',
      );
    }

    return _InstallationTransactionJournal(
      operation: operation as String,
      skinId: skinId,
      destinationName: destinationName,
      committed: committed,
      selectionBefore: selectionBefore,
      candidateName: candidateName,
      previousName: previousName,
      removedName: removedName,
      hadDestination: hadDestination,
      candidateDigest: candidateDigest as String?,
      metadataFiles: metadataFiles,
      publicationMarker: publicationMarker,
    );
  }
}

Map<String, dynamic> _transactionMap(Object? value, String field) {
  if (value is! Map<String, dynamic>) {
    throw FormatException('Invalid installation journal $field');
  }
  return value;
}

void _requireExactKeys(
  Map<String, dynamic> map,
  Set<String> expected,
  String field,
) {
  if (map.length != expected.length || !map.keys.every(expected.contains)) {
    throw FormatException('Unexpected installation journal $field');
  }
}

String? _optionalChildName(Object? value, String prefix, String field) {
  if (value == null) return null;
  if (value is! String ||
      !value.startsWith(prefix) ||
      value.length > 160 ||
      !_transactionChildNamePattern.hasMatch(value) ||
      !isSafePathComponent(value)) {
    throw FormatException('Invalid installation journal $field');
  }
  return value;
}

void _validateDurableMetadataSnapshot(String fileName, String contents) {
  if (contents.codeUnits.any(
    (unit) => unit < 0x20 && unit != 0x0a && unit != 0x0d && unit != 0x09,
  )) {
    throw FormatException('Invalid control in journal snapshot for $fileName');
  }
  final dynamic decoded;
  try {
    decoded = jsonDecode(contents);
  } catch (_) {
    throw FormatException('Invalid JSON in journal snapshot for $fileName');
  }
  switch (fileName) {
    case _skinMetadataFileName:
      final map = _transactionMap(decoded, 'skin metadata snapshot');
      for (final entry in map.entries) {
        if (!isManagedSkinIdentifier(entry.key)) {
          throw const FormatException('Invalid skin metadata snapshot key');
        }
        final value = _transactionMap(
          entry.value,
          'skin metadata snapshot value',
        );
        final metadata = WebUIReaMetadata.fromStorageJson(value);
        if (metadata.skinId != entry.key ||
            !isManagedSkinIdentifier(metadata.manifestId)) {
          throw const FormatException(
            'Invalid skin metadata snapshot identity',
          );
        }
      }
    case _remoteBundledRegistryFileName:
    case _assetSeededRegistryFileName:
      if (decoded is! List) {
        throw FormatException('Invalid list snapshot for $fileName');
      }
      for (final skinId in decoded) {
        if (skinId is! String || !isManagedSkinIdentifier(skinId)) {
          throw FormatException('Invalid skin id in snapshot for $fileName');
        }
      }
    case _detachedRecoveryFileName:
      final map = _transactionMap(decoded, 'detached recovery snapshot');
      for (final entry in map.entries) {
        if (!isManagedSkinIdentifier(entry.key)) {
          throw const FormatException('Invalid detached recovery snapshot key');
        }
        final fingerprint = entry.value;
        if (fingerprint is! String ||
            fingerprint.isEmpty ||
            fingerprint.length > 256) {
          throw const FormatException(
            'Invalid detached recovery snapshot fingerprint',
          );
        }
      }
    case _installationIdReservationsFileName:
      _decodeInstallationIdReservations(contents);
  }
}

Future<String?> _readDurableFileContents(File file) async {
  final type = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file) {
    throw FileSystemException(
      'Durable metadata path is not a regular file',
      file.path,
    );
  }
  final stat = await file.stat();
  if (stat.size > _maxInstallTransactionJournalBytes) {
    throw FileSystemException('Durable metadata file is too large', file.path);
  }
  return file.readAsString();
}

Future<void> _writeDurableFileContents(File file, String? contents) async {
  final type = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (contents == null) {
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file) {
      throw FileSystemException(
        'Durable metadata path is not a regular file',
        file.path,
      );
    }
    await file.delete();
    return;
  }
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.file) {
    throw FileSystemException(
      'Durable metadata path is not a regular file',
      file.path,
    );
  }
  final temp = File(
    p.join(
      file.parent.path,
      '.${p.basename(file.path)}.tmp_${WebUIStorage._newInstallationId()}',
    ),
  );
  try {
    await temp.writeAsString(contents, flush: true);
    await temp.rename(file.path);
  } catch (_) {
    try {
      if (temp.existsSync()) temp.deleteSync();
    } catch (_) {}
    rethrow;
  }
}
