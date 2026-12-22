import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/scale_preference.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/services/storage/new_owner_retention_preflight.dart';
import 'package:reaprime/src/util/safe_path.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

const int newOwnerResetJournalSchemaVersion = 2;

const int newOwnerResetJournalLegacySchemaVersion = 1;

const String newOwnerResetJournalFileName = 'new-owner-reset-journal.json';

const String newOwnerResetJournalStagingFileName =
    '$newOwnerResetJournalFileName.tmp';

const int newOwnerRetainedPreparedSchemaVersion = 3;

const String newOwnerRetainedPreparedStateName = 'retentionPrepared';

const int newOwnerRetainedPreparedEnvelopeMaxBytes = 64 * 1024;

const String newOwnerRetainedSkinPackageFileName = 'retained-skin-package.zip';

const String newOwnerRetainedSkinPackageStagingFileName =
    'retained-skin-package.zip.staging';

const int newOwnerRetainedSkinPackageMaxBytes = 32 * 1024 * 1024;

const String _bundledSkinAssetPrefix = 'assets/bundled_skins/';

const String _bundledSkinArchiveSuffix = '.zip';

enum NewOwnerResetState { resetting, ready, handoffArmed }

enum NewOwnerResetStage { deletion, restoration, verification }

final class RetainedSkinReference {
  const RetainedSkinReference({
    required this.skinId,
    String? manifestId,
    required this.packageId,
  }) : manifestId = manifestId ?? skinId;

  static const Set<String> _keys = {'skinId', 'packageId'};
  static const Set<String> _allowedKeys = {'skinId', 'manifestId', 'packageId'};

  final String skinId;
  final String manifestId;
  final String packageId;

  Map<String, Object?> toJson() => {
    'skinId': skinId,
    if (manifestId != skinId) 'manifestId': manifestId,
    'packageId': packageId,
  };

  static RetainedSkinReference fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException(
        'journal retained skin must be a JSON object',
      );
    }
    _rejectUnknownKeys(json, _allowedKeys, 'journal retained skin');
    _requireKeys(json, _keys, 'journal retained skin');
    final skinId = _requireNonEmptyString(json['skinId'], 'skinId');
    final manifestId = json.containsKey('manifestId')
        ? _requireNonEmptyString(json['manifestId'], 'manifestId')
        : skinId;
    return RetainedSkinReference(
      skinId: skinId,
      manifestId: manifestId,
      packageId: _requireNonEmptyString(json['packageId'], 'packageId'),
    );
  }
}

final class NewOwnerResetRetainedConfiguration {
  const NewOwnerResetRetainedConfiguration({
    this.preferredMachineId,
    this.preferredScaleId,
    this.skin,
  }) : machineMetadata = null,
       scaleMetadata = null,
       completeness = NewOwnerResetPayloadCompleteness.legacy;

  const NewOwnerResetRetainedConfiguration._complete({
    required this.preferredMachineId,
    required this.preferredScaleId,
    required this.skin,
    required this.machineMetadata,
    required this.scaleMetadata,
  }) : completeness = NewOwnerResetPayloadCompleteness.complete;

  factory NewOwnerResetRetainedConfiguration.fromPreflight({
    required NewOwnerRetentionPreflightResult retention,
    required CleanSkinSourceQualification skinSource,
  }) {
    final allowlist = switch (retention) {
      NewOwnerRetentionAccepted(:final allowlist) => allowlist,
      NewOwnerRetentionRejected(:final reason) =>
        throw NewOwnerResetRetainedConfigurationException(
          'retention preflight was rejected (${reason.name})',
        ),
    };
    if (!skinSource.isQualified) {
      throw NewOwnerResetRetainedConfigurationException(
        'clean skin source was not qualified (${skinSource.status.name})',
      );
    }
    if (skinSource.skinId != allowlist.skin.skinId) {
      throw NewOwnerResetRetainedConfigurationException(
        'qualified clean skin source "${skinSource.skinId}" does not match the '
        'retained skin "${allowlist.skin.skinId}"',
      );
    }
    if (skinSource.manifestId != allowlist.skin.manifestId) {
      throw NewOwnerResetRetainedConfigurationException(
        'qualified clean skin source declares '
        '"${skinSource.manifestId}", not the retained manifest '
        '"${allowlist.skin.manifestId}"',
      );
    }
    if (!isManagedSkinIdentifier(allowlist.skin.skinId)) {
      throw NewOwnerResetRetainedConfigurationException(
        'retained skin "${allowlist.skin.skinId}" is not a managed skin '
        'identifier',
      );
    }
    if (!isManagedSkinIdentifier(allowlist.skin.manifestId)) {
      throw NewOwnerResetRetainedConfigurationException(
        'retained manifest "${allowlist.skin.manifestId}" is not a managed '
        'skin identifier',
      );
    }
    final bundledAssetKey = skinSource.bundledAssetKey!;
    if (!_isBundledAssetKey(bundledAssetKey)) {
      throw NewOwnerResetRetainedConfigurationException(
        'qualified clean skin source asset key is not a bundled asset key: '
        '"$bundledAssetKey"',
      );
    }
    return _validated(
      NewOwnerResetRetainedConfiguration._complete(
        preferredMachineId: allowlist.preferredMachineId,
        preferredScaleId: allowlist.preferredScaleId,
        skin: RetainedSkinReference(
          skinId: allowlist.skin.skinId,
          manifestId: allowlist.skin.manifestId,
          packageId: bundledAssetKey,
        ),
        machineMetadata: allowlist.machineMetadata,
        scaleMetadata: allowlist.scaleMetadata,
      ),
    );
  }

  static NewOwnerResetRetainedConfiguration _validated(
    NewOwnerResetRetainedConfiguration candidate,
  ) {
    try {
      return fromJson(
        jsonDecode(jsonEncode(candidate.toJson())),
        schemaVersion: newOwnerResetJournalSchemaVersion,
      );
    } on FormatException catch (error) {
      throw NewOwnerResetRetainedConfigurationException(error.message);
    }
  }

  static const Set<String> _legacyKeys = {
    'preferredMachineId',
    'preferredScaleId',
    'skin',
  };

  static const Set<String> _completeKeys = {
    'preferredMachineId',
    'preferredScaleId',
    'skin',
    'machineMetadata',
    'scaleMetadata',
  };

  final String? preferredMachineId;
  final String? preferredScaleId;
  final RetainedSkinReference? skin;
  final RetainedDeviceMetadata? machineMetadata;
  final RetainedDeviceMetadata? scaleMetadata;
  final NewOwnerResetPayloadCompleteness completeness;

  /// Whether the retained payload carries the complete v2 shape.
  ///
  /// Structural payload completeness only: this is not execution authority for
  /// a destructive reset.
  bool get isComplete =>
      completeness == NewOwnerResetPayloadCompleteness.complete;

  int get schemaVersion => isComplete
      ? newOwnerResetJournalSchemaVersion
      : newOwnerResetJournalLegacySchemaVersion;

  Map<String, Object?> toJson() => {
    'preferredMachineId': preferredMachineId,
    'preferredScaleId': preferredScaleId,
    'skin': skin?.toJson(),
    if (isComplete) ...{
      'machineMetadata': _metadataToJson(machineMetadata),
      'scaleMetadata': _metadataToJson(scaleMetadata),
    },
  };

  static NewOwnerResetRetainedConfiguration fromJson(
    Object? json, {
    required int schemaVersion,
  }) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException(
        'journal retained configuration must be a JSON object',
      );
    }
    if (schemaVersion != newOwnerResetJournalSchemaVersion &&
        schemaVersion != newOwnerResetJournalLegacySchemaVersion) {
      throw FormatException(
        'unsupported journal schema version "$schemaVersion"',
      );
    }
    final complete = schemaVersion == newOwnerResetJournalSchemaVersion;
    final keys = complete ? _completeKeys : _legacyKeys;
    _rejectUnknownKeys(json, keys, 'journal retained configuration');
    _requireKeys(json, keys, 'journal retained configuration');
    final preferredMachineId = _optionalNonEmptyString(
      json['preferredMachineId'],
      'preferredMachineId',
    );
    final preferredScaleId = _optionalNonEmptyString(
      json['preferredScaleId'],
      'preferredScaleId',
    );
    final rawSkin = json['skin'];
    final skin = rawSkin == null
        ? null
        : RetainedSkinReference.fromJson(rawSkin);
    if (!complete) {
      return NewOwnerResetRetainedConfiguration(
        preferredMachineId: preferredMachineId,
        preferredScaleId: preferredScaleId,
        skin: skin,
      );
    }
    if (skin == null) {
      throw const FormatException(
        'complete journal retained configuration requires a selected skin',
      );
    }
    _requireManagedSkinId(skin.skinId);
    _requireManagedSkinManifestId(skin.manifestId);
    _requireBundledAssetKey(skin.packageId);
    final machineMetadata = _optionalMetadataFromJson(
      json['machineMetadata'],
      'machineMetadata',
    );
    final scaleMetadata = _optionalMetadataFromJson(
      json['scaleMetadata'],
      'scaleMetadata',
    );
    final inconsistency = _selectionMetadataInconsistency(
      preferredMachineId: preferredMachineId,
      machineMetadata: machineMetadata,
      preferredScaleId: preferredScaleId,
      scaleMetadata: scaleMetadata,
    );
    if (inconsistency != null) throw FormatException(inconsistency);
    return NewOwnerResetRetainedConfiguration._complete(
      preferredMachineId: preferredMachineId,
      preferredScaleId: preferredScaleId,
      skin: skin,
      machineMetadata: machineMetadata,
      scaleMetadata: scaleMetadata,
    );
  }
}

enum NewOwnerResetPayloadCompleteness { legacy, complete }

final class NewOwnerResetRetainedConfigurationException implements Exception {
  const NewOwnerResetRetainedConfigurationException(this.message);

  final String message;

  @override
  String toString() => 'NewOwnerResetRetainedConfigurationException: $message';
}

final class NewOwnerResetJournalRecord {
  const NewOwnerResetJournalRecord._({
    required this.state,
    required this.retained,
    this.stage,
    this.armedBySessionId,
  });

  const NewOwnerResetJournalRecord.resetting({
    required NewOwnerResetStage stage,
    required NewOwnerResetRetainedConfiguration retained,
  }) : this._(
         state: NewOwnerResetState.resetting,
         stage: stage,
         retained: retained,
       );

  const NewOwnerResetJournalRecord.ready({
    required NewOwnerResetRetainedConfiguration retained,
  }) : this._(state: NewOwnerResetState.ready, retained: retained);

  const NewOwnerResetJournalRecord.handoffArmed({
    required NewOwnerResetRetainedConfiguration retained,
    required String armedBySessionId,
  }) : this._(
         state: NewOwnerResetState.handoffArmed,
         retained: retained,
         armedBySessionId: armedBySessionId,
       );

  static const Set<String> _keys = {
    'schemaVersion',
    'state',
    'stage',
    'retained',
    'armedBySessionId',
  };

  final NewOwnerResetState state;
  final NewOwnerResetStage? stage;
  final NewOwnerResetRetainedConfiguration retained;
  final String? armedBySessionId;

  Map<String, Object?> toJson() => {
    'schemaVersion': retained.schemaVersion,
    'state': state.name,
    'stage': stage?.name,
    'retained': retained.toJson(),
    'armedBySessionId': armedBySessionId,
  };

  static NewOwnerResetJournalRecord fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('journal record must be a JSON object');
    }
    _rejectUnknownKeys(json, _keys, 'journal record');
    _requireKeys(json, _keys, 'journal record');

    final version = json['schemaVersion'];
    if (version is! int ||
        (version != newOwnerResetJournalSchemaVersion &&
            version != newOwnerResetJournalLegacySchemaVersion)) {
      throw FormatException('unsupported journal schema version "$version"');
    }

    final state = _enumByName(
      NewOwnerResetState.values,
      json['state'],
      'state',
    );
    final stageName = json['stage'];
    final stage = stageName == null
        ? null
        : _enumByName(NewOwnerResetStage.values, stageName, 'stage');
    final armedBySessionId = _optionalNonEmptyString(
      json['armedBySessionId'],
      'armedBySessionId',
    );

    if (state == NewOwnerResetState.resetting && stage == null) {
      throw const FormatException('resetting journal requires a stage');
    }
    if (state != NewOwnerResetState.resetting && stage != null) {
      throw FormatException(
        'journal state ${state.name} must not carry a stage',
      );
    }
    if (state == NewOwnerResetState.handoffArmed && armedBySessionId == null) {
      throw const FormatException(
        'handoff-armed journal requires armedBySessionId',
      );
    }
    if (state != NewOwnerResetState.handoffArmed && armedBySessionId != null) {
      throw FormatException(
        'journal state ${state.name} must not carry armedBySessionId',
      );
    }

    return NewOwnerResetJournalRecord._(
      state: state,
      stage: stage,
      retained: NewOwnerResetRetainedConfiguration.fromJson(
        json['retained'],
        schemaVersion: version,
      ),
      armedBySessionId: armedBySessionId,
    );
  }
}

sealed class NewOwnerResetJournalReadResult {
  const NewOwnerResetJournalReadResult();
}

final class NewOwnerResetJournalAbsent extends NewOwnerResetJournalReadResult {
  const NewOwnerResetJournalAbsent();
}

final class NewOwnerResetJournalPresent extends NewOwnerResetJournalReadResult {
  const NewOwnerResetJournalPresent(this.record);

  final NewOwnerResetJournalRecord record;
}

final class NewOwnerResetJournalUnreadable
    extends NewOwnerResetJournalReadResult {
  const NewOwnerResetJournalUnreadable(this.reason);

  final String reason;
}

final class NewOwnerResetJournalStateException implements Exception {
  const NewOwnerResetJournalStateException(this.message);

  final String message;

  @override
  String toString() => 'NewOwnerResetJournalStateException: $message';
}

/// Revocable authority to mutate one journal handle.
///
/// The owning composition creates exactly one lease, attaches it to the handle
/// it publishes, and revokes it before dropping the ownership that makes the
/// handle authoritative. Revocation is monotonic: nothing restores it, and
/// [NewOwnerResetJournal.load] never reissues authority.
final class NewOwnerResetJournalLease {
  bool get isRevoked => _revoked;

  var _revoked = false;

  void revoke() {
    _revoked = true;
  }
}

final class NewOwnerResetJournalLeaseRevokedException implements Exception {
  const NewOwnerResetJournalLeaseRevokedException(this.message);

  final String message;

  @override
  String toString() => 'NewOwnerResetJournalLeaseRevokedException: $message';
}

final class NewOwnerResetJournalWriteException implements Exception {
  const NewOwnerResetJournalWriteException(this.message);

  final String message;

  @override
  String toString() => 'NewOwnerResetJournalWriteException: $message';
}

/// A persistence failure whose durable outcome is unknown: the previous state,
/// the requested state, and an unreadable file are all still possible.
///
/// Callers must treat this as uncertain, never as absent or as a clean failure.
final class NewOwnerResetJournalIndeterminateWriteException
    extends NewOwnerResetJournalWriteException {
  const NewOwnerResetJournalIndeterminateWriteException(super.message);

  @override
  String toString() =>
      'NewOwnerResetJournalIndeterminateWriteException: $message';
}

abstract interface class NewOwnerResetJournalStore {
  NewOwnerResetJournalReadResult read();
  void write(NewOwnerResetJournalRecord record);
  void delete();
}

/// Filesystem seam for [NewOwnerResetJournalFileStore].
///
/// Production uses [IoNewOwnerResetJournalFileOperations]; tests inject staged
/// write, flush, close, rename and delete faults at the exact syscall boundary
/// the store depends on.
abstract interface class NewOwnerResetJournalFileOperations {
  FileSystemEntityType typeSync(String path);
  List<int> readBytesSync(String path);
  int lengthSync(String path);
  NewOwnerResetJournalStagedWrite openStaged(String path);
  void renameSync(String from, String to);
  void deleteSync(String path);
}

abstract interface class NewOwnerResetJournalBoundedFileRead {
  Uint8List readBytesBoundedSync(String path, {required int maxBytes});
}

abstract interface class NewOwnerResetJournalDirectoryObservation {
  List<String> listEntryNamesSync(String path);
}

final class NewOwnerResetJournalReadBoundExceeded extends FileSystemException {
  NewOwnerResetJournalReadBoundExceeded(String path, this.maxBytes)
    : super('file exceeds the $maxBytes byte read bound', path);

  final int maxBytes;
}

abstract interface class NewOwnerResetJournalStagedWrite {
  void writeBytes(List<int> bytes);
  void flush();
  void close();
}

final class IoNewOwnerResetJournalFileOperations
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead,
        NewOwnerResetJournalDirectoryObservation {
  const IoNewOwnerResetJournalFileOperations();

  @override
  FileSystemEntityType typeSync(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  @override
  List<String> listEntryNamesSync(String path) =>
      Directory(path)
          .listSync(recursive: false, followLinks: false)
          .map((entity) => p.basename(entity.path))
          .toList(growable: false);

  @override
  List<int> readBytesSync(String path) => File(path).readAsBytesSync();

  @override
  int lengthSync(String path) => File(path).lengthSync();

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) {
    final handle = File(path).openSync();
    try {
      final available = handle.lengthSync();
      if (available > maxBytes) {
        throw NewOwnerResetJournalReadBoundExceeded(path, maxBytes);
      }
      final bytes = Uint8List(available);
      var offset = 0;
      while (offset < available) {
        final read = handle.readIntoSync(bytes, offset, available);
        if (read <= 0) {
          throw FileSystemException('file shrank while being read', path);
        }
        offset += read;
      }
      return bytes;
    } finally {
      handle.closeSync();
    }
  }

  @override
  NewOwnerResetJournalStagedWrite openStaged(String path) =>
      _IoNewOwnerResetJournalStagedWrite(
        File(path).openSync(mode: FileMode.writeOnly),
      );

  @override
  void renameSync(String from, String to) => File(from).renameSync(to);

  @override
  void deleteSync(String path) => File(path).deleteSync();
}

final class _IoNewOwnerResetJournalStagedWrite
    implements NewOwnerResetJournalStagedWrite {
  _IoNewOwnerResetJournalStagedWrite(this._handle);

  final RandomAccessFile _handle;

  @override
  void writeBytes(List<int> bytes) => _handle.writeFromSync(bytes);

  @override
  void flush() => _handle.flushSync();

  @override
  void close() => _handle.closeSync();
}

final class NewOwnerResetJournalFileStore implements NewOwnerResetJournalStore {
  NewOwnerResetJournalFileStore(
    this.file, {
    this.operations = const IoNewOwnerResetJournalFileOperations(),
  });

  final File file;
  final NewOwnerResetJournalFileOperations operations;

  @override
  NewOwnerResetJournalReadResult read() {
    final type = operations.typeSync(file.path);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      return NewOwnerResetJournalUnreadable(
        'journal path is a $type, not a readable regular file',
      );
    }
    final List<int> bytes;
    try {
      bytes = operations.readBytesSync(file.path);
    } on PathNotFoundException {
      if (type == FileSystemEntityType.notFound) {
        return const NewOwnerResetJournalAbsent();
      }
      return const NewOwnerResetJournalUnreadable(
        'journal file disappeared while being read',
      );
    } on FileSystemException catch (error) {
      return NewOwnerResetJournalUnreadable(
        'journal file could not be read: ${error.message}',
      );
    }
    final String raw;
    try {
      raw = utf8.decode(bytes);
    } on FormatException catch (error) {
      return NewOwnerResetJournalUnreadable(
        'journal content is not valid UTF-8: ${error.message}',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      return NewOwnerResetJournalUnreadable(
        'journal state is not valid JSON: ${error.message}',
      );
    }
    try {
      return NewOwnerResetJournalPresent(
        NewOwnerResetJournalRecord.fromJson(decoded),
      );
    } on FormatException catch (error) {
      return NewOwnerResetJournalUnreadable(error.message);
    }
  }

  @override
  void write(NewOwnerResetJournalRecord record) {
    final payload = utf8.encode(jsonEncode(record.toJson()));
    final staged = File('${file.path}.tmp');
    _requireReplaceablePath(file, 'journal');
    _requireReplaceablePath(staged, 'journal staging');
    final previous = _capturePriorState();

    FileSystemException? failure;
    NewOwnerResetJournalStagedWrite? open;
    try {
      open = operations.openStaged(staged.path);
      open.writeBytes(payload);
      open.flush();
      open.close();
      open = null;
      operations.renameSync(staged.path, file.path);
      return;
    } on FileSystemException catch (error) {
      failure = error;
    } finally {
      if (open != null) {
        try {
          open.close();
        } on FileSystemException {
          failure ??= const FileSystemException(
            'journal staging file could not be closed',
          );
        }
      }
    }
    _discardStagedQuietly(staged);
    switch (_observeReplacement(record, previous)) {
      case _JournalWriteOutcome.committed:
        return;
      case _JournalWriteOutcome.rejected:
        throw NewOwnerResetJournalWriteException(
          'journal could not be written: ${_describe(failure)}',
        );
      case _JournalWriteOutcome.indeterminate:
        throw NewOwnerResetJournalIndeterminateWriteException(
          'journal write outcome is unknown: ${_describe(failure)}',
        );
    }
  }

  @override
  void delete() {
    _requireReplaceablePath(file, 'journal');
    FileSystemException? failure;
    try {
      operations.deleteSync(file.path);
      return;
    } on PathNotFoundException catch (error) {
      failure = error;
    } on FileSystemException catch (error) {
      failure = error;
    }
    switch (_observePresence()) {
      case _JournalPresence.absent:
        return;
      case _JournalPresence.unknown:
        throw NewOwnerResetJournalIndeterminateWriteException(
          'journal deletion outcome is unknown: ${_describe(failure)}',
        );
      case _JournalPresence.present:
        break;
    }
    switch (read()) {
      case NewOwnerResetJournalPresent():
        throw NewOwnerResetJournalWriteException(
          'journal could not be deleted: ${_describe(failure)}',
        );
      case NewOwnerResetJournalAbsent():
      case NewOwnerResetJournalUnreadable():
        throw NewOwnerResetJournalIndeterminateWriteException(
          'journal deletion left unreadable recovery state: '
          '${_describe(failure)}',
        );
    }
  }

  /// The durable record this owner observed immediately before staging a
  /// replacement.
  ///
  /// Returns `null` for an absent journal and never stages anything when the
  /// current marker cannot be read, so unknown recovery state is not
  /// overwritten.
  NewOwnerResetJournalRecord? _capturePriorState() {
    switch (read()) {
      case NewOwnerResetJournalAbsent():
        return null;
      case NewOwnerResetJournalPresent(:final record):
        return record;
      case NewOwnerResetJournalUnreadable(:final reason):
        throw NewOwnerResetJournalWriteException(
          'journal state cannot be read ($reason); refusing to overwrite '
          'unknown recovery state',
        );
    }
  }

  /// Classifies a failed replace against the record it tried to publish and
  /// the durable state captured before staging.
  ///
  /// Only the intended record is a commit; only the prior record, or continued
  /// absence with no prior marker, is a rejection. Any other readable content,
  /// a lost marker, or unreadable state is indeterminate.
  _JournalWriteOutcome _observeReplacement(
    NewOwnerResetJournalRecord intended,
    NewOwnerResetJournalRecord? previous,
  ) {
    switch (read()) {
      case NewOwnerResetJournalPresent(:final record):
        if (_matchesRecord(record, intended)) {
          return _JournalWriteOutcome.committed;
        }
        if (previous != null && _matchesRecord(record, previous)) {
          return _JournalWriteOutcome.rejected;
        }
        return _JournalWriteOutcome.indeterminate;
      case NewOwnerResetJournalAbsent():
        return previous == null
            ? _JournalWriteOutcome.rejected
            : _JournalWriteOutcome.indeterminate;
      case NewOwnerResetJournalUnreadable():
        return _JournalWriteOutcome.indeterminate;
    }
  }

  _JournalPresence _observePresence() {
    try {
      operations.lengthSync(file.path);
    } on PathNotFoundException {
      return _JournalPresence.absent;
    } on FileSystemException {
      return _JournalPresence.unknown;
    }
    return _JournalPresence.present;
  }

  NewOwnerRetainedSkinPackageSnapshot preserveRetainedSkinPackage({
    required Directory recoveryRoot,
    required CleanSkinSourceAcquisition acquisition,
  }) {
    final source = _acquiredRetainedSkinPackage(acquisition);
    final handle = NewOwnerRetainedSkinPackageHandle(
      skinId: source.skinId,
      bundledAssetKey: source.bundledAssetKey,
      byteLength: source.bytes.length,
      sha256Hex: _sha256Hex(source.bytes),
    );
    final bounded = _requireBoundedReads();
    final observation = _requireDirectoryObservation();
    final paths = _retainedSkinPackagePaths(
      _requireRecoveryRootPath(recoveryRoot),
    );
    _requireNoRetainedSkinPackageStaging(observation, paths);
    switch (_observeRetainedEntry(
      observation,
      paths,
      newOwnerRetainedSkinPackageFileName,
      paths.slotPath,
    )) {
      case _RetainedEntryAbsent():
        break;
      case _RetainedEntryPresent(type: final type)
          when type == FileSystemEntityType.file:
        final existing = _readRetainedSkinPackageSlot(
          bounded,
          paths.slotPath,
          newOwnerRetainedSkinPackageMaxBytes,
        );
        if (_isRetainedSkinPackage(handle, existing)) {
          return NewOwnerRetainedSkinPackageSnapshot(
            handle: handle,
            bytesPublished: false,
          );
        }
        throw const NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.slotConflict,
          'the fixed retained skin package slot already holds different bytes; '
          'refusing to overwrite them',
        );
      case _RetainedEntryPresent(:final type):
        throw NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.slotNotRegularEntity,
          'the fixed retained skin package slot is a $type, not a regular file',
        );
      case _RetainedEntryUnresolved(:final detail):
        throw NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.slotPresenceUnresolved,
          'the fixed retained skin package slot is not corroborated as absent '
          'in the trusted recovery root ($detail); refusing to classify, read '
          'or overwrite it',
        );
    }
    _publishRetainedSkinPackage(
      paths,
      source.bytes,
      handle,
      bounded,
      observation,
    );
    return NewOwnerRetainedSkinPackageSnapshot(
      handle: handle,
      bytesPublished: true,
    );
  }

  NewOwnerRetainedSkinPackageReadResult readRetainedSkinPackage({
    required Directory recoveryRoot,
    required NewOwnerRetainedSkinPackageHandle expected,
  }) {
    try {
      final bounded = _requireBoundedReads();
      final observation = _requireDirectoryObservation();
      final paths = _retainedSkinPackagePaths(
        _requireRecoveryRootPath(recoveryRoot),
      );
      _requireNoRetainedSkinPackageStaging(observation, paths);
      switch (_observeRetainedEntry(
        observation,
        paths,
        newOwnerRetainedSkinPackageFileName,
        paths.slotPath,
      )) {
        case _RetainedEntryAbsent():
          throw const NewOwnerRetainedSkinPackageException(
            NewOwnerRetainedSkinPackageRejection.slotAbsent,
            'no retained skin package is stored in the fixed slot',
          );
        case _RetainedEntryPresent(type: final type)
            when type == FileSystemEntityType.file:
          break;
        case _RetainedEntryPresent(:final type):
          throw NewOwnerRetainedSkinPackageException(
            NewOwnerRetainedSkinPackageRejection.slotNotRegularEntity,
            'the fixed retained skin package slot is a $type, not a regular '
            'file',
          );
        case _RetainedEntryUnresolved(:final detail):
          throw NewOwnerRetainedSkinPackageException(
            NewOwnerRetainedSkinPackageRejection.slotPresenceUnresolved,
            'the fixed retained skin package slot is not corroborated as absent '
            'in the trusted recovery root ($detail); refusing to classify or '
            'read it',
          );
      }
      final bytes = _readRetainedSkinPackageSlot(
        bounded,
        paths.slotPath,
        expected.byteLength,
      );
      if (bytes.length != expected.byteLength) {
        throw NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.slotLengthMismatch,
          'the retained skin package slot holds ${bytes.length} bytes, not the '
          'expected ${expected.byteLength}',
        );
      }
      if (_sha256Hex(bytes) != expected.sha256Hex) {
        throw const NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.slotDigestMismatch,
          'the retained skin package slot bytes do not match the expected '
          'SHA-256 digest',
        );
      }
      return NewOwnerRetainedSkinPackageBytes(
        handle: expected,
        archiveBytes: bytes,
      );
    } on NewOwnerRetainedSkinPackageException catch (error) {
      return NewOwnerRetainedSkinPackageRejected(error.reason, error.message);
    }
  }

  NewOwnerPreparedRetentionSnapshot prepareRetainedRecovery({
    required Directory recoveryRoot,
    required NewOwnerResetRetainedConfiguration retained,
    required CleanSkinSourceAcquisition acquisition,
  }) {
    try {
      return _prepareRetainedRecovery(
        recoveryRoot: recoveryRoot,
        retained: retained,
        acquisition: acquisition,
      );
    } on NewOwnerRetainedSkinPackageException catch (error) {
      throw _preparedException(error);
    } on _TrustedRootListingException catch (error) {
      throw NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.directoryEnumerationFailed,
        error.message,
      );
    }
  }

  NewOwnerPreparedRetentionReadResult readPreparedRetainedRecovery({
    required Directory recoveryRoot,
  }) {
    try {
      return _readPreparedRetainedRecovery(recoveryRoot);
    } on NewOwnerPreparedRetentionException catch (error) {
      return NewOwnerPreparedRetentionRejected(
        error.reason,
        error.message,
        packageRejection: error.packageRejection,
      );
    } on NewOwnerRetainedSkinPackageException catch (error) {
      final translated = _preparedException(error);
      return NewOwnerPreparedRetentionRejected(
        translated.reason,
        translated.message,
        packageRejection: translated.packageRejection,
      );
    } on _TrustedRootListingException catch (error) {
      return NewOwnerPreparedRetentionRejected(
        NewOwnerPreparedRetentionRejection.directoryEnumerationFailed,
        error.message,
      );
    }
  }

  NewOwnerPreparedRetentionSnapshot _prepareRetainedRecovery({
    required Directory recoveryRoot,
    required NewOwnerResetRetainedConfiguration retained,
    required CleanSkinSourceAcquisition acquisition,
  }) {
    final paths = _retainedSkinPackagePaths(
      _requireRecoveryRootPath(recoveryRoot),
    );
    final journalPath = _requirePreparedSlotPath(paths.rootPath);
    final prepared = _preparedEnvelopeFor(retained, acquisition);
    final payload = utf8.encode(_encodePreparedEnvelope(prepared.envelope));
    if (payload.length > newOwnerRetainedPreparedEnvelopeMaxBytes) {
      throw NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.envelopeExceedsBound,
        'the prepared envelope would be ${payload.length} bytes, beyond the '
        '$newOwnerRetainedPreparedEnvelopeMaxBytes byte read bound',
      );
    }
    final bounded = _requireBoundedReads();
    final observation = _requireDirectoryObservation();
    final journalStagingPath = '$journalPath.tmp';

    _requireNoRetainedSkinPackageStaging(observation, paths);
    _requirePreparedNameAbsent(
      observation,
      paths.rootPath,
      newOwnerResetJournalStagingFileName,
      journalStagingPath,
      const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.journalStagingOccupied,
        'a journal staging entity is already present; refusing to overwrite or '
        'discard it',
      ),
    );

    switch (_observeTrustedEntry(
      observation,
      paths.rootPath,
      newOwnerResetJournalFileName,
      journalPath,
    )) {
      case _RetainedEntryAbsent():
        break;
      case _RetainedEntryPresent(type: final type)
          when type == FileSystemEntityType.file:
        final existing = _readPreparedEnvelope(bounded, journalPath);
        if (_encodePreparedEnvelope(existing) !=
            _encodePreparedEnvelope(prepared.envelope)) {
          throw const NewOwnerPreparedRetentionException(
            NewOwnerPreparedRetentionRejection.envelopeConflict,
            'a different recovery record is already persisted; refusing to '
            'overwrite it',
          );
        }
        _requireVerifiedRetainedPackage(
          recoveryRoot,
          prepared.envelope.package,
          exactBytes: prepared.sourceBytes,
        );
        return NewOwnerPreparedRetentionSnapshot(
          retained: existing.retained,
          package: existing.package,
          published: false,
        );
      case _RetainedEntryPresent(:final type):
        throw NewOwnerPreparedRetentionException(
          NewOwnerPreparedRetentionRejection.envelopeNotRegularEntity,
          'the recovery marker path is a $type, not a regular file',
        );
      case _RetainedEntryUnresolved(:final detail):
        throw NewOwnerPreparedRetentionException(
          NewOwnerPreparedRetentionRejection.envelopePresenceUnresolved,
          'the recovery marker is not corroborated as absent in the owned root '
          '($detail); refusing to write',
        );
    }

    preserveRetainedSkinPackage(
      recoveryRoot: recoveryRoot,
      acquisition: acquisition,
    );
    _publishPreparedEnvelope(
      payload,
      prepared.envelope,
      prepared.sourceBytes,
      bounded,
      observation,
      recoveryRoot,
      paths,
      journalPath,
    );
    return NewOwnerPreparedRetentionSnapshot(
      retained: prepared.envelope.retained,
      package: prepared.envelope.package,
      published: true,
    );
  }

  NewOwnerPreparedRetentionReadResult _readPreparedRetainedRecovery(
    Directory recoveryRoot,
  ) {
    final paths = _retainedSkinPackagePaths(
      _requireRecoveryRootPath(recoveryRoot),
    );
    final journalPath = _requirePreparedSlotPath(paths.rootPath);
    final bounded = _requireBoundedReads();
    final observation = _requireDirectoryObservation();
    final journalStagingPath = '$journalPath.tmp';

    _requireNoRetainedSkinPackageStaging(observation, paths);
    _requirePreparedNameAbsent(
      observation,
      paths.rootPath,
      newOwnerResetJournalStagingFileName,
      journalStagingPath,
      const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.journalStagingOccupied,
        'a journal staging entity is present, so the recorded envelope is not '
        'the only recovery evidence',
      ),
    );
    switch (_observeTrustedEntry(
      observation,
      paths.rootPath,
      newOwnerResetJournalFileName,
      journalPath,
    )) {
      case _RetainedEntryAbsent():
        throw const NewOwnerPreparedRetentionException(
          NewOwnerPreparedRetentionRejection.envelopeAbsent,
          'no prepared retention envelope is recorded in the owned recovery root',
        );
      case _RetainedEntryPresent(type: final type)
          when type == FileSystemEntityType.file:
        break;
      case _RetainedEntryPresent(:final type):
        throw NewOwnerPreparedRetentionException(
          NewOwnerPreparedRetentionRejection.envelopeNotRegularEntity,
          'the recovery marker path is a $type, not a regular file',
        );
      case _RetainedEntryUnresolved(:final detail):
        throw NewOwnerPreparedRetentionException(
          NewOwnerPreparedRetentionRejection.envelopePresenceUnresolved,
          'the recovery marker is not corroborated as present in the owned root '
          '($detail); refusing to read it',
        );
    }
    final envelope = _readPreparedEnvelope(bounded, journalPath);
    final bytes = _requireVerifiedRetainedPackage(
      recoveryRoot,
      envelope.package,
    );
    return NewOwnerPreparedRetentionRetained(
      envelope: envelope,
      archiveBytes: bytes,
    );
  }

  ({NewOwnerRetainedPreparedEnvelope envelope, Uint8List sourceBytes})
  _preparedEnvelopeFor(
    NewOwnerResetRetainedConfiguration retained,
    CleanSkinSourceAcquisition acquisition,
  ) {
    if (!retained.isComplete) {
      throw const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.invalidSelection,
        'a prepared envelope requires the complete v2 retained selection',
      );
    }
    final source = _acquiredRetainedSkinPackage(acquisition);
    final handle = NewOwnerRetainedSkinPackageHandle(
      skinId: source.skinId,
      bundledAssetKey: source.bundledAssetKey,
      byteLength: source.bytes.length,
      sha256Hex: _sha256Hex(source.bytes),
    );
    final skin = retained.skin!;
    if (handle.skinId != skin.skinId ||
        source.manifestId != skin.manifestId ||
        handle.bundledAssetKey != skin.packageId) {
      throw const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.invalidSelection,
        'the acquired clean source identity does not match the recorded '
        'retained selection',
      );
    }
    return (
      envelope: NewOwnerRetainedPreparedEnvelope(
        retained: retained,
        package: handle,
      ),
      sourceBytes: source.bytes,
    );
  }

  Uint8List _requireVerifiedRetainedPackage(
    Directory recoveryRoot,
    NewOwnerRetainedSkinPackageHandle expected, {
    Uint8List? exactBytes,
  }) {
    switch (readRetainedSkinPackage(
      recoveryRoot: recoveryRoot,
      expected: expected,
    )) {
      case NewOwnerRetainedSkinPackageBytes(:final archiveBytes):
        if (exactBytes != null && !_sameBytes(exactBytes, archiveBytes)) {
          throw const NewOwnerPreparedRetentionException(
            NewOwnerPreparedRetentionRejection.packageRejected,
            'the retained package bytes do not equal the acquired source bytes',
          );
        }
        return archiveBytes;
      case NewOwnerRetainedSkinPackageRejected(:final reason, :final message):
        throw NewOwnerPreparedRetentionException(
          NewOwnerPreparedRetentionRejection.packageRejected,
          message,
          packageRejection: reason,
        );
    }
  }

  NewOwnerRetainedPreparedEnvelope _readPreparedEnvelope(
    NewOwnerResetJournalBoundedFileRead bounded,
    String path,
  ) {
    final Uint8List bytes;
    try {
      bytes = bounded.readBytesBoundedSync(
        path,
        maxBytes: newOwnerRetainedPreparedEnvelopeMaxBytes,
      );
    } on NewOwnerResetJournalReadBoundExceeded {
      throw const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.envelopeExceedsBound,
        'the recovery marker is longer than the '
        '$newOwnerRetainedPreparedEnvelopeMaxBytes byte read bound',
      );
    } on FileSystemException catch (error) {
      throw NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.envelopeUnreadable,
        'the recovery marker could not be read: ${error.message}',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException catch (error) {
      throw NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.envelopeUnreadable,
        'the recovery marker is not a decodable prepared envelope: '
        '${error.message}',
      );
    }
    try {
      return NewOwnerRetainedPreparedEnvelope.fromJson(decoded);
    } on FormatException catch (error) {
      throw NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.envelopeUnreadable,
        error.message,
      );
    }
  }

  void _requirePreparedNameAbsent(
    NewOwnerResetJournalDirectoryObservation observation,
    String rootPath,
    String name,
    String path,
    NewOwnerPreparedRetentionException occupied,
  ) {
    switch (_observeTrustedEntry(observation, rootPath, name, path)) {
      case _RetainedEntryAbsent():
        return;
      case _RetainedEntryPresent(:final type):
        throw NewOwnerPreparedRetentionException(
          occupied.reason,
          '${occupied.message} ($type)',
        );
      case _RetainedEntryUnresolved(:final detail):
        throw NewOwnerPreparedRetentionException(
          occupied.reason,
          '${occupied.message} ($detail)',
        );
    }
  }

  String _requirePreparedSlotPath(String rootPath) {
    final journalPath = p.join(rootPath, newOwnerResetJournalFileName);
    if (_containsRawParentComponent(file.path) ||
        !p.equals(file.path, journalPath)) {
      throw const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.journalSlotMismatch,
        'the store file is not the fixed journal slot inside the supplied owned '
        'recovery root',
      );
    }
    return journalPath;
  }

  void _publishPreparedEnvelope(
    List<int> payload,
    NewOwnerRetainedPreparedEnvelope envelope,
    Uint8List sourceBytes,
    NewOwnerResetJournalBoundedFileRead bounded,
    NewOwnerResetJournalDirectoryObservation observation,
    Directory recoveryRoot,
    _RetainedSkinPackagePaths paths,
    String journalPath,
  ) {
    final journalStagingPath = '$journalPath.tmp';
    FileSystemException? failure;
    NewOwnerResetJournalStagedWrite? open;
    var publishing = false;
    try {
      open = operations.openStaged(journalStagingPath);
      open.writeBytes(payload);
      open.flush();
      open.close();
      open = null;
      publishing = true;
      operations.renameSync(journalStagingPath, journalPath);
    } on FileSystemException catch (error) {
      failure = error;
    } finally {
      if (open != null) {
        try {
          open.close();
        } on FileSystemException {
          failure ??= const FileSystemException(
            'prepared envelope staging file could not be closed',
          );
        }
      }
    }
    if (_preparedPublicationVerified(
      bounded,
      observation,
      recoveryRoot,
      paths,
      journalPath,
      payload,
      envelope,
      sourceBytes,
    )) {
      return;
    }
    if (failure == null) {
      throw const NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.publicationUnverified,
        'the prepared envelope and package could not be verified as exactly '
        'published with no staging evidence left behind',
      );
    }
    throw NewOwnerPreparedRetentionException(
      publishing
          ? NewOwnerPreparedRetentionRejection.publicationUnverified
          : NewOwnerPreparedRetentionRejection.writeFailed,
      'prepared envelope ${publishing ? 'publication' : 'staging write'} failed '
      '(${failure.message}) and the prepared envelope and package could not be '
      'verified as exactly published with no staging evidence left behind',
    );
  }

  bool _preparedPublicationVerified(
    NewOwnerResetJournalBoundedFileRead bounded,
    NewOwnerResetJournalDirectoryObservation observation,
    Directory recoveryRoot,
    _RetainedSkinPackagePaths paths,
    String journalPath,
    List<int> payload,
    NewOwnerRetainedPreparedEnvelope envelope,
    Uint8List sourceBytes,
  ) {
    if (!_preparedEnvelopeBytesMatch(bounded, journalPath, payload)) {
      return false;
    }
    if (!_observedAbsentAfterPublication(
      observation,
      paths.rootPath,
      newOwnerResetJournalStagingFileName,
      '$journalPath.tmp',
    )) {
      return false;
    }
    if (!_observedAbsentAfterPublication(
      observation,
      paths.rootPath,
      newOwnerRetainedSkinPackageStagingFileName,
      paths.stagingPath,
    )) {
      return false;
    }
    switch (readRetainedSkinPackage(
      recoveryRoot: recoveryRoot,
      expected: envelope.package,
    )) {
      case NewOwnerRetainedSkinPackageBytes(:final archiveBytes):
        return _sameBytes(sourceBytes, archiveBytes);
      case NewOwnerRetainedSkinPackageRejected():
        return false;
    }
  }

  bool _preparedEnvelopeBytesMatch(
    NewOwnerResetJournalBoundedFileRead bounded,
    String path,
    List<int> expected,
  ) {
    if (operations.typeSync(path) != FileSystemEntityType.file) {
      return false;
    }
    try {
      final bytes = bounded.readBytesBoundedSync(
        path,
        maxBytes: newOwnerRetainedPreparedEnvelopeMaxBytes,
      );
      return _sameBytes(expected, bytes);
    } on FileSystemException {
      return false;
    }
  }

  _AcquiredRetainedSkinPackage _acquiredRetainedSkinPackage(
    CleanSkinSourceAcquisition acquisition,
  ) {
    final skinId = acquisition.skinId;
    final manifestId = acquisition.manifestId;
    final bundledAssetKey = acquisition.bundledAssetKey;
    final bytes = acquisition.archiveBytes;
    if (!acquisition.isAcquired ||
        skinId == null ||
        manifestId == null ||
        bundledAssetKey == null ||
        bytes == null) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.sourceNotAcquired,
        'only a successful clean skin source acquisition can be preserved',
      );
    }
    if (!isManagedSkinIdentifier(skinId) ||
        !isManagedSkinIdentifier(manifestId) ||
        !_isBundledAssetKey(bundledAssetKey)) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.invalidSourceIdentity,
        'the acquired source does not carry a managed skin identifier, '
        'manifest identifier and a bundled asset key',
      );
    }
    if (bytes.isEmpty || bytes.length > newOwnerRetainedSkinPackageMaxBytes) {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.invalidSourceBytes,
        'the acquired package is ${bytes.length} bytes, outside the supported '
        '1..$newOwnerRetainedSkinPackageMaxBytes range',
      );
    }
    return _AcquiredRetainedSkinPackage(
      skinId: skinId,
      manifestId: manifestId,
      bundledAssetKey: bundledAssetKey,
      bytes: bytes,
    );
  }

  NewOwnerResetJournalBoundedFileRead _requireBoundedReads() {
    final operations = this.operations;
    if (operations is! NewOwnerResetJournalBoundedFileRead) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.boundedReadUnavailable,
        'the injected file operations cannot bound a read, so retained skin '
        'package bytes cannot be verified',
      );
    }
    return operations as NewOwnerResetJournalBoundedFileRead;
  }

  NewOwnerResetJournalDirectoryObservation _requireDirectoryObservation() {
    final operations = this.operations;
    if (operations is! NewOwnerResetJournalDirectoryObservation) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.directoryObservationUnavailable,
        'the injected file operations cannot observe trusted recovery root '
        'directory entries, so a retained skin package name can be corroborated '
        'neither as present nor as absent',
      );
    }
    return operations as NewOwnerResetJournalDirectoryObservation;
  }

  _RetainedEntryObservation _observeRetainedEntry(
    NewOwnerResetJournalDirectoryObservation observation,
    _RetainedSkinPackagePaths paths,
    String name,
    String path,
  ) {
    try {
      return _observeTrustedEntry(observation, paths.rootPath, name, path);
    } on _TrustedRootListingException catch (error) {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed,
        error.message,
      );
    }
  }

  _RetainedEntryObservation _observeTrustedEntry(
    NewOwnerResetJournalDirectoryObservation observation,
    String rootPath,
    String name,
    String path,
  ) {
    final type = operations.typeSync(path);
    if (type != FileSystemEntityType.notFound) {
      return _RetainedEntryPresent(type);
    }
    if (_rootEntryNamesLeaveAbsenceUnresolved(observation, rootPath, name)) {
      return const _RetainedEntryUnresolved(
        'the trusted root lists an entry whose name equals the fixed name up to '
        'ASCII case or is not plain ASCII, so the name equivalence a required '
        'absence needs is not established',
      );
    }
    return const _RetainedEntryAbsent();
  }

  bool _rootEntryNamesLeaveAbsenceUnresolved(
    NewOwnerResetJournalDirectoryObservation observation,
    String rootPath,
    String name,
  ) {
    final List<String> names;
    try {
      names = observation.listEntryNamesSync(rootPath);
    } on FileSystemException catch (error) {
      throw _TrustedRootListingException(
        'the trusted root entries could not be observed: ${error.message}',
      );
    }
    final target = _asciiFolded(name);
    if (target == null) {
      return true;
    }
    return names.any((observed) {
      final folded = _asciiFolded(observed);
      return folded == null || folded == target;
    });
  }

  static String? _asciiFolded(String name) {
    final folded = StringBuffer();
    for (final unit in name.codeUnits) {
      if (unit > 0x7f) {
        return null;
      }
      folded.writeCharCode(unit >= 0x41 && unit <= 0x5a ? unit + 0x20 : unit);
    }
    return folded.toString();
  }

  bool _observedAbsentAfterPublication(
    NewOwnerResetJournalDirectoryObservation observation,
    String rootPath,
    String name,
    String path,
  ) {
    try {
      return _observeTrustedEntry(observation, rootPath, name, path)
          is _RetainedEntryAbsent;
    } on _TrustedRootListingException {
      return false;
    }
  }

  String _requireRecoveryRootPath(Directory recoveryRoot) {
    final boundary = _recoveryRootBoundary(recoveryRoot.path);
    if (boundary == null) {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
        'the supplied recovery root "${recoveryRoot.path}" does not name one '
        'unambiguous directory boundary',
      );
    }
    final type = operations.typeSync(boundary);
    if (type != FileSystemEntityType.directory) {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
        'the supplied recovery root "$boundary" is a $type rather than an '
        'existing directory',
      );
    }
    return boundary;
  }

  _RetainedSkinPackagePaths _retainedSkinPackagePaths(String rootPath) {
    return _RetainedSkinPackagePaths(
      rootPath: rootPath,
      slotPath: p.join(rootPath, newOwnerRetainedSkinPackageFileName),
      stagingPath: p.join(rootPath, newOwnerRetainedSkinPackageStagingFileName),
    );
  }

  void _requireNoRetainedSkinPackageStaging(
    NewOwnerResetJournalDirectoryObservation observation,
    _RetainedSkinPackagePaths paths,
  ) {
    switch (_observeRetainedEntry(
      observation,
      paths,
      newOwnerRetainedSkinPackageStagingFileName,
      paths.stagingPath,
    )) {
      case _RetainedEntryAbsent():
        return;
      case _RetainedEntryPresent(:final type):
        throw NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.stagingOccupied,
          'a retained skin package staging entity ($type) is already present; '
          'refusing to overwrite or discard it',
        );
      case _RetainedEntryUnresolved(:final detail):
        throw NewOwnerRetainedSkinPackageException(
          NewOwnerRetainedSkinPackageRejection.stagingOccupied,
          'a retained skin package staging entry is not corroborated as absent '
          'in the trusted recovery root ($detail); refusing to overwrite or '
          'discard it',
        );
    }
  }

  Uint8List _readRetainedSkinPackageSlot(
    NewOwnerResetJournalBoundedFileRead bounded,
    String path,
    int maxBytes,
  ) {
    try {
      return bounded.readBytesBoundedSync(path, maxBytes: maxBytes);
    } on NewOwnerResetJournalReadBoundExceeded {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.slotExceedsBound,
        'the retained skin package slot is longer than the $maxBytes byte '
        'read bound',
      );
    } on FileSystemException catch (error) {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.slotUnreadable,
        'the retained skin package slot could not be read: ${error.message}',
      );
    }
  }

  bool _isRetainedSkinPackage(
    NewOwnerRetainedSkinPackageHandle handle,
    Uint8List bytes,
  ) =>
      bytes.length == handle.byteLength &&
      _sha256Hex(bytes) == handle.sha256Hex;

  bool _slotMatches(
    NewOwnerResetJournalBoundedFileRead bounded,
    _RetainedSkinPackagePaths paths,
    NewOwnerRetainedSkinPackageHandle handle,
  ) {
    if (operations.typeSync(paths.slotPath) != FileSystemEntityType.file) {
      return false;
    }
    try {
      final bytes = bounded.readBytesBoundedSync(
        paths.slotPath,
        maxBytes: newOwnerRetainedSkinPackageMaxBytes,
      );
      return _isRetainedSkinPackage(handle, bytes);
    } on FileSystemException {
      return false;
    }
  }

  void _publishRetainedSkinPackage(
    _RetainedSkinPackagePaths paths,
    Uint8List bytes,
    NewOwnerRetainedSkinPackageHandle handle,
    NewOwnerResetJournalBoundedFileRead bounded,
    NewOwnerResetJournalDirectoryObservation observation,
  ) {
    FileSystemException? failure;
    NewOwnerResetJournalStagedWrite? open;
    var publishing = false;
    try {
      open = operations.openStaged(paths.stagingPath);
      open.writeBytes(bytes);
      open.flush();
      open.close();
      open = null;
      publishing = true;
      operations.renameSync(paths.stagingPath, paths.slotPath);
    } on FileSystemException catch (error) {
      failure = error;
    } finally {
      if (open != null) {
        try {
          open.close();
        } on FileSystemException {
          failure ??= const FileSystemException(
            'retained skin package staging file could not be closed',
          );
        }
      }
    }
    if (_slotMatches(bounded, paths, handle) &&
        _observedAbsentAfterPublication(
          observation,
          paths.rootPath,
          newOwnerRetainedSkinPackageStagingFileName,
          paths.stagingPath,
        )) {
      return;
    }
    if (failure == null) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.publicationUnverified,
        'the retained skin package could not be verified as exactly published '
        'with no staging evidence left behind',
      );
    }
    throw NewOwnerRetainedSkinPackageException(
      publishing
          ? NewOwnerRetainedSkinPackageRejection.publicationUnverified
          : NewOwnerRetainedSkinPackageRejection.writeFailed,
      'retained skin package '
      '${publishing ? 'publication' : 'staging write'} failed '
      '(${failure.message}) and the retained package could not be verified as '
      'exactly published with no staging evidence left behind',
    );
  }
}

enum _JournalWriteOutcome { committed, rejected, indeterminate }

enum _JournalPresence { absent, present, unknown }

String _describe(FileSystemException? error) =>
    error?.message ?? 'no filesystem error was reported';

final class NewOwnerRetainedSkinPackageHandle {
  const NewOwnerRetainedSkinPackageHandle._({
    required this.skinId,
    required this.bundledAssetKey,
    required this.byteLength,
    required this.sha256Hex,
  });

  factory NewOwnerRetainedSkinPackageHandle({
    required String skinId,
    required String bundledAssetKey,
    required int byteLength,
    required String sha256Hex,
  }) {
    if (!isManagedSkinIdentifier(skinId)) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.invalidHandle,
        'the retained package handle does not carry a managed skin identifier',
      );
    }
    if (!_isBundledAssetKey(bundledAssetKey)) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.invalidHandle,
        'the retained package handle does not carry a bundled asset key',
      );
    }
    if (byteLength <= 0 || byteLength > newOwnerRetainedSkinPackageMaxBytes) {
      throw NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.invalidHandle,
        'the retained package handle byte length is outside 1..'
        '$newOwnerRetainedSkinPackageMaxBytes',
      );
    }
    if (!_sha256HexPattern.hasMatch(sha256Hex)) {
      throw const NewOwnerRetainedSkinPackageException(
        NewOwnerRetainedSkinPackageRejection.invalidHandle,
        'the retained package handle digest is not a lowercase SHA-256 hex '
        'string',
      );
    }
    return NewOwnerRetainedSkinPackageHandle._(
      skinId: skinId,
      bundledAssetKey: bundledAssetKey,
      byteLength: byteLength,
      sha256Hex: sha256Hex,
    );
  }

  final String skinId;
  final String bundledAssetKey;
  final int byteLength;
  final String sha256Hex;
}

enum NewOwnerRetainedSkinPackageRejection {
  sourceNotAcquired,
  invalidSourceIdentity,
  invalidSourceBytes,
  invalidHandle,
  recoveryRootUnavailable,
  stagingOccupied,
  slotNotRegularEntity,
  slotConflict,
  slotAbsent,
  slotUnreadable,
  slotExceedsBound,
  slotLengthMismatch,
  slotDigestMismatch,
  boundedReadUnavailable,
  writeFailed,
  publicationUnverified,
  directoryObservationUnavailable,
  directoryEnumerationFailed,
  slotPresenceUnresolved,
}

final class NewOwnerRetainedSkinPackageException implements Exception {
  const NewOwnerRetainedSkinPackageException(this.reason, this.message);

  final NewOwnerRetainedSkinPackageRejection reason;
  final String message;

  @override
  String toString() =>
      'NewOwnerRetainedSkinPackageException: ${reason.name}: $message';
}

final class NewOwnerRetainedSkinPackageSnapshot {
  const NewOwnerRetainedSkinPackageSnapshot({
    required this.handle,
    required this.bytesPublished,
  });

  final NewOwnerRetainedSkinPackageHandle handle;
  final bool bytesPublished;
}

sealed class NewOwnerRetainedSkinPackageReadResult {
  const NewOwnerRetainedSkinPackageReadResult();
}

final class NewOwnerRetainedSkinPackageBytes
    extends NewOwnerRetainedSkinPackageReadResult {
  NewOwnerRetainedSkinPackageBytes({
    required this.handle,
    required Uint8List archiveBytes,
  }) : _archiveBytes = Uint8List.fromList(archiveBytes);

  final NewOwnerRetainedSkinPackageHandle handle;
  final Uint8List _archiveBytes;

  Uint8List get archiveBytes => Uint8List.fromList(_archiveBytes);
}

final class NewOwnerRetainedSkinPackageRejected
    extends NewOwnerRetainedSkinPackageReadResult {
  const NewOwnerRetainedSkinPackageRejected(this.reason, this.message);

  final NewOwnerRetainedSkinPackageRejection reason;
  final String message;
}

final _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

final class _RetainedSkinPackagePaths {
  const _RetainedSkinPackagePaths({
    required this.rootPath,
    required this.slotPath,
    required this.stagingPath,
  });

  final String rootPath;
  final String slotPath;
  final String stagingPath;
}

final class _RawPathComponent {
  const _RawPathComponent(this.end, this.text);

  final int end;
  final String text;
}

sealed class _RetainedEntryObservation {
  const _RetainedEntryObservation();
}

final class _RetainedEntryAbsent extends _RetainedEntryObservation {
  const _RetainedEntryAbsent();
}

final class _RetainedEntryPresent extends _RetainedEntryObservation {
  const _RetainedEntryPresent(this.type);

  final FileSystemEntityType type;
}

final class _RetainedEntryUnresolved extends _RetainedEntryObservation {
  const _RetainedEntryUnresolved(this.detail);

  final String detail;
}

final class _AcquiredRetainedSkinPackage {
  const _AcquiredRetainedSkinPackage({
    required this.skinId,
    required this.manifestId,
    required this.bundledAssetKey,
    required this.bytes,
  });

  final String skinId;
  final String manifestId;
  final String bundledAssetKey;
  final Uint8List bytes;
}

final class _TrustedRootListingException implements Exception {
  const _TrustedRootListingException(this.message);

  final String message;
}

final class NewOwnerRetainedPreparedEnvelope {
  const NewOwnerRetainedPreparedEnvelope._({
    required this.retained,
    required this.package,
  });

  factory NewOwnerRetainedPreparedEnvelope({
    required NewOwnerResetRetainedConfiguration retained,
    required NewOwnerRetainedSkinPackageHandle package,
  }) {
    try {
      return fromJson(
        jsonDecode(
          jsonEncode(
            NewOwnerRetainedPreparedEnvelope._(
              retained: retained,
              package: package,
            ).toJson(),
          ),
        ),
      );
    } on FormatException catch (error) {
      throw NewOwnerPreparedRetentionException(
        NewOwnerPreparedRetentionRejection.invalidSelection,
        error.message,
      );
    }
  }

  static const Set<String> _keys = {
    'schemaVersion',
    'state',
    'retained',
    'package',
  };

  static const Set<String> _packageKeys = {
    'skinId',
    'bundledAssetKey',
    'byteLength',
    'sha256Hex',
  };

  final NewOwnerResetRetainedConfiguration retained;
  final NewOwnerRetainedSkinPackageHandle package;

  Map<String, Object?> toJson() => {
    'schemaVersion': newOwnerRetainedPreparedSchemaVersion,
    'state': newOwnerRetainedPreparedStateName,
    'retained': retained.toJson(),
    'package': {
      'skinId': package.skinId,
      'bundledAssetKey': package.bundledAssetKey,
      'byteLength': package.byteLength,
      'sha256Hex': package.sha256Hex,
    },
  };

  static NewOwnerRetainedPreparedEnvelope fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('prepared envelope must be a JSON object');
    }
    _rejectUnknownKeys(json, _keys, 'prepared envelope');
    _requireKeys(json, _keys, 'prepared envelope');
    final version = json['schemaVersion'];
    if (version is! int || version != newOwnerRetainedPreparedSchemaVersion) {
      throw FormatException(
        'unsupported prepared envelope schema version "$version"',
      );
    }
    if (json['state'] != newOwnerRetainedPreparedStateName) {
      throw FormatException(
        'unsupported prepared envelope state "${json['state']}"',
      );
    }
    final NewOwnerResetRetainedConfiguration retained;
    try {
      retained = NewOwnerResetRetainedConfiguration.fromJson(
        json['retained'],
        schemaVersion: newOwnerResetJournalSchemaVersion,
      );
    } on FormatException catch (error) {
      throw FormatException(
        'prepared envelope retained payload: ${error.message}',
      );
    }
    final rawPackage = json['package'];
    if (rawPackage is! Map<String, dynamic>) {
      throw const FormatException(
        'prepared envelope package must be a JSON object',
      );
    }
    _rejectUnknownKeys(rawPackage, _packageKeys, 'prepared envelope package');
    _requireKeys(rawPackage, _packageKeys, 'prepared envelope package');
    final byteLength = rawPackage['byteLength'];
    if (byteLength is! int) {
      throw const FormatException(
        'prepared envelope package "byteLength" must be an integer',
      );
    }
    final NewOwnerRetainedSkinPackageHandle package;
    try {
      package = NewOwnerRetainedSkinPackageHandle(
        skinId: _requireNonEmptyString(rawPackage['skinId'], 'skinId'),
        bundledAssetKey: _requireNonEmptyString(
          rawPackage['bundledAssetKey'],
          'bundledAssetKey',
        ),
        byteLength: byteLength,
        sha256Hex: _requireNonEmptyString(rawPackage['sha256Hex'], 'sha256Hex'),
      );
    } on NewOwnerRetainedSkinPackageException catch (error) {
      throw FormatException('prepared envelope package: ${error.message}');
    }
    final skin = retained.skin!;
    if (package.skinId != skin.skinId) {
      throw const FormatException(
        'prepared envelope package skin does not match the recorded retained '
        'skin',
      );
    }
    if (package.bundledAssetKey != skin.packageId) {
      throw const FormatException(
        'prepared envelope package identity does not match the recorded retained '
        'package',
      );
    }
    return NewOwnerRetainedPreparedEnvelope._(
      retained: retained,
      package: package,
    );
  }
}

enum NewOwnerPreparedRetentionRejection {
  invalidSelection,
  recoveryRootUnavailable,
  journalSlotMismatch,
  boundedReadUnavailable,
  directoryObservationUnavailable,
  directoryEnumerationFailed,
  journalStagingOccupied,
  envelopeAbsent,
  envelopeNotRegularEntity,
  envelopePresenceUnresolved,
  envelopeUnreadable,
  envelopeExceedsBound,
  envelopeConflict,
  packageRejected,
  writeFailed,
  publicationUnverified,
}

final class NewOwnerPreparedRetentionException implements Exception {
  const NewOwnerPreparedRetentionException(
    this.reason,
    this.message, {
    this.packageRejection,
  });

  final NewOwnerPreparedRetentionRejection reason;
  final String message;
  final NewOwnerRetainedSkinPackageRejection? packageRejection;

  @override
  String toString() =>
      'NewOwnerPreparedRetentionException: ${reason.name}: $message';
}

final class NewOwnerPreparedRetentionSnapshot {
  const NewOwnerPreparedRetentionSnapshot({
    required this.retained,
    required this.package,
    required this.published,
  });

  final NewOwnerResetRetainedConfiguration retained;
  final NewOwnerRetainedSkinPackageHandle package;

  final bool published;
}

sealed class NewOwnerPreparedRetentionReadResult {
  const NewOwnerPreparedRetentionReadResult();
}

final class NewOwnerPreparedRetentionRetained
    extends NewOwnerPreparedRetentionReadResult {
  NewOwnerPreparedRetentionRetained({
    required this.envelope,
    required Uint8List archiveBytes,
  }) : _archiveBytes = Uint8List.fromList(archiveBytes);

  final NewOwnerRetainedPreparedEnvelope envelope;
  final Uint8List _archiveBytes;

  NewOwnerResetRetainedConfiguration get retained => envelope.retained;

  NewOwnerRetainedSkinPackageHandle get package => envelope.package;

  Uint8List get archiveBytes => Uint8List.fromList(_archiveBytes);
}

final class NewOwnerPreparedRetentionRejected
    extends NewOwnerPreparedRetentionReadResult {
  const NewOwnerPreparedRetentionRejected(
    this.reason,
    this.message, {
    this.packageRejection,
  });

  final NewOwnerPreparedRetentionRejection reason;
  final String message;
  final NewOwnerRetainedSkinPackageRejection? packageRejection;
}

NewOwnerPreparedRetentionException _preparedException(
  NewOwnerRetainedSkinPackageException error,
) {
  final reason = switch (error.reason) {
    NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable =>
      NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
    NewOwnerRetainedSkinPackageRejection.boundedReadUnavailable =>
      NewOwnerPreparedRetentionRejection.boundedReadUnavailable,
    NewOwnerRetainedSkinPackageRejection.directoryObservationUnavailable =>
      NewOwnerPreparedRetentionRejection.directoryObservationUnavailable,
    NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed =>
      NewOwnerPreparedRetentionRejection.directoryEnumerationFailed,
    NewOwnerRetainedSkinPackageRejection.sourceNotAcquired ||
    NewOwnerRetainedSkinPackageRejection.invalidSourceIdentity ||
    NewOwnerRetainedSkinPackageRejection.invalidSourceBytes =>
      NewOwnerPreparedRetentionRejection.invalidSelection,
    _ => NewOwnerPreparedRetentionRejection.packageRejected,
  };
  return NewOwnerPreparedRetentionException(
    reason,
    error.message,
    packageRejection: error.reason,
  );
}

String _encodePreparedEnvelope(NewOwnerRetainedPreparedEnvelope envelope) =>
    jsonEncode(envelope.toJson());

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

final class NewOwnerResetJournal {
  NewOwnerResetJournal(
    this._store, {
    required String processSessionId,
    required NewOwnerResetJournalLease authority,
  }) : _processSessionId = processSessionId,
       _lease = authority {
    if (processSessionId.trim().isEmpty) {
      throw ArgumentError.value(
        processSessionId,
        'processSessionId',
        'must be a non-empty opaque process-session identity',
      );
    }
  }

  final NewOwnerResetJournalStore _store;
  final String _processSessionId;
  final NewOwnerResetJournalLease _lease;
  var _loaded = false;
  var _unreadable = false;
  var _durableStateUnknown = false;
  NewOwnerResetJournalRecord? _record;

  NewOwnerResetJournalRecord? get record => _record;

  /// True when a persistence operation failed without establishing whether it
  /// committed. No further mutation is allowed until [load] succeeds again.
  bool get durableStateUnknown => _durableStateUnknown;

  String get processSessionId => _processSessionId;

  NewOwnerResetJournalReadResult load() {
    final result = _store.read();
    switch (result) {
      case NewOwnerResetJournalAbsent():
        _record = null;
        _unreadable = false;
      case NewOwnerResetJournalPresent(:final record):
        _record = record;
        _unreadable = false;
      case NewOwnerResetJournalUnreadable():
        _record = null;
        _unreadable = true;
    }
    _loaded = true;
    _durableStateUnknown = false;
    return result;
  }

  void beginReset({required NewOwnerResetRetainedConfiguration retained}) {
    _requireModifiable();
    final existing = _record;
    if (existing != null) {
      throw NewOwnerResetJournalStateException(
        'a reset journal already exists in state ${existing.state.name}; '
        'resume it instead of starting a new reset',
      );
    }
    _publish(
      NewOwnerResetJournalRecord.resetting(
        stage: NewOwnerResetStage.deletion,
        retained: retained,
      ),
    );
  }

  void completeStage(NewOwnerResetStage stage) {
    final current = _requireRecord();
    if (current.state != NewOwnerResetState.resetting) {
      throw NewOwnerResetJournalStateException(
        'stage ${stage.name} cannot complete while the journal is '
        '${current.state.name}',
      );
    }
    final outstanding = current.stage!;
    if (stage.index < outstanding.index) return;
    if (stage.index > outstanding.index) {
      throw NewOwnerResetJournalStateException(
        'cannot complete ${stage.name} while ${outstanding.name} is '
        'outstanding',
      );
    }
    final next = stage == NewOwnerResetStage.verification
        ? null
        : NewOwnerResetStage.values[stage.index + 1];
    _publish(
      next == null
          ? NewOwnerResetJournalRecord.ready(retained: current.retained)
          : NewOwnerResetJournalRecord.resetting(
              stage: next,
              retained: current.retained,
            ),
    );
  }

  void acknowledgeHandoff() {
    final current = _requireRecord();
    if (current.state != NewOwnerResetState.ready) {
      throw NewOwnerResetJournalStateException(
        'handoff can only be acknowledged from '
        '${NewOwnerResetState.ready.name}, not ${current.state.name}',
      );
    }
    _publish(
      NewOwnerResetJournalRecord.handoffArmed(
        retained: current.retained,
        armedBySessionId: _processSessionId,
      ),
    );
  }

  void consumeHandoff() {
    final current = _requireRecord();
    if (current.state != NewOwnerResetState.handoffArmed) {
      throw NewOwnerResetJournalStateException(
        'no armed handoff to consume (state ${current.state.name})',
      );
    }
    if (current.armedBySessionId == _processSessionId) {
      throw NewOwnerResetJournalStateException(
        'the acknowledging process session must not consume its own handoff',
      );
    }
    _requireUndisputedDurableState();
    try {
      _store.delete();
    } on NewOwnerResetJournalIndeterminateWriteException {
      _durableStateUnknown = true;
      rethrow;
    }
    _record = null;
  }

  void _publish(NewOwnerResetJournalRecord record) {
    final encoded = jsonEncode(record.toJson());
    final NewOwnerResetJournalRecord reparsed;
    try {
      reparsed = NewOwnerResetJournalRecord.fromJson(jsonDecode(encoded));
    } on FormatException catch (error) {
      throw NewOwnerResetJournalWriteException(
        'journal record failed schema validation before any write: '
        '${error.message}',
      );
    }
    if (jsonEncode(reparsed.toJson()) != encoded) {
      throw const NewOwnerResetJournalWriteException(
        'journal record is not losslessly representable',
      );
    }
    _requireUndisputedDurableState();
    try {
      _store.write(record);
    } on NewOwnerResetJournalIndeterminateWriteException {
      _durableStateUnknown = true;
      rethrow;
    }
    _record = record;
  }

  /// Refuses to advance state this owner can no longer prove it owns.
  void _requireUndisputedDurableState() {
    final expected = _record;
    final result = _store.read();
    switch (result) {
      case NewOwnerResetJournalPresent(:final record):
        if (expected != null && _matchesRecord(record, expected)) {
          return;
        }
      case NewOwnerResetJournalAbsent():
        if (expected == null) return;
      case NewOwnerResetJournalUnreadable(:final reason):
        throw NewOwnerResetJournalWriteException(
          'the journal on disk cannot be read ($reason); refusing to change '
          'recovery state',
        );
    }
    throw const NewOwnerResetJournalWriteException(
      'the journal changed on disk since this owner loaded it; refusing to '
      'change recovery state without reloading it',
    );
  }

  void _requireModifiable() {
    if (_lease.isRevoked) {
      throw const NewOwnerResetJournalLeaseRevokedException(
        'the owning composition released this journal handle, so it cannot '
        'change recovery state',
      );
    }
    if (!_loaded) {
      throw const NewOwnerResetJournalStateException(
        'load() must succeed before the journal is modified',
      );
    }
    if (_durableStateUnknown) {
      throw const NewOwnerResetJournalStateException(
        'the durable journal state is unknown; reload before changing '
        'recovery state',
      );
    }
    if (_unreadable) {
      throw const NewOwnerResetJournalStateException(
        'the journal is unreadable; refusing to overwrite recovery state',
      );
    }
  }

  NewOwnerResetJournalRecord _requireRecord() {
    _requireModifiable();
    final current = _record;
    if (current == null) {
      throw const NewOwnerResetJournalStateException('no reset journal exists');
    }
    return current;
  }
}

String _encodeRecord(NewOwnerResetJournalRecord record) =>
    jsonEncode(record.toJson());

bool _matchesRecord(
  NewOwnerResetJournalRecord candidate,
  NewOwnerResetJournalRecord expected,
) => _encodeRecord(candidate) == _encodeRecord(expected);

const int _pathSeparatorUnit = 0x2f;
const int _windowsPathSeparatorUnit = 0x5c;
const int _nulUnit = 0x00;
const int _colonUnit = 0x3a;

bool _isRawPathSeparator(int unit) =>
    unit == _pathSeparatorUnit ||
    (Platform.isWindows && unit == _windowsPathSeparatorUnit);

bool _isAsciiLetterUnit(int unit) =>
    (unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a);

int _rawPathPrefixEnd(String path) {
  var index = 0;
  if (Platform.isWindows &&
      path.length >= 2 &&
      path.codeUnitAt(1) == _colonUnit &&
      _isAsciiLetterUnit(path.codeUnitAt(0))) {
    index = 2;
  }
  while (index < path.length && _isRawPathSeparator(path.codeUnitAt(index))) {
    index++;
  }
  return index;
}

List<_RawPathComponent> _rawPathComponents(String path, {int from = 0}) {
  final components = <_RawPathComponent>[];
  var start = -1;
  for (var index = from; index <= path.length; index++) {
    final isSeparator =
        index < path.length && _isRawPathSeparator(path.codeUnitAt(index));
    if (!isSeparator && index < path.length) {
      if (start < 0) start = index;
      continue;
    }
    if (start >= 0) {
      components.add(_RawPathComponent(index, path.substring(start, index)));
      start = -1;
    }
  }
  return components;
}

String? _recoveryRootBoundary(String rawPath) {
  if (rawPath.isEmpty || rawPath.codeUnits.contains(_nulUnit)) return null;
  final prefixEnd = _rawPathPrefixEnd(rawPath);
  final components = _rawPathComponents(rawPath, from: prefixEnd);
  for (final component in components) {
    if (component.text == '..') return null;
  }
  var kept = components.length;
  while (kept > 0 && components[kept - 1].text == '.') {
    kept--;
  }
  if (kept == 0) {
    final prefix = rawPath.substring(0, prefixEnd);
    return prefix.isEmpty ? '.' : prefix;
  }
  return rawPath.substring(0, components[kept - 1].end);
}

bool _containsRawParentComponent(String path) {
  for (final component in _rawPathComponents(
    path,
    from: _rawPathPrefixEnd(path),
  )) {
    if (component.text == '..') return true;
  }
  return false;
}

FileSystemEntityType _requireReplaceablePath(File target, String label) {
  final type = FileSystemEntity.typeSync(target.path, followLinks: false);
  if (type == FileSystemEntityType.file ||
      type == FileSystemEntityType.notFound) {
    return type;
  }
  throw NewOwnerResetJournalWriteException(
    '$label path is a $type, not a regular file or an absent file',
  );
}

void _discardStagedQuietly(File staged) {
  try {
    if (FileSystemEntity.typeSync(staged.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return;
    }
    staged.deleteSync();
  } on FileSystemException {
    return;
  }
}

void _rejectUnknownKeys(
  Map<String, dynamic> json,
  Set<String> allowed,
  String label,
) {
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('$label has unexpected field "$key"');
    }
  }
}

void _requireKeys(
  Map<String, dynamic> json,
  Set<String> required,
  String label,
) {
  for (final key in required) {
    if (!json.containsKey(key)) {
      throw FormatException('$label is missing field "$key"');
    }
  }
}

String _requireNonEmptyString(Object? value, String field) {
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('journal field "$field" must be a non-empty string');
  }
  return value;
}

String? _optionalNonEmptyString(Object? value, String field) {
  if (value == null) return null;
  return _requireNonEmptyString(value, field);
}

Map<String, Object?>? _metadataToJson(RetainedDeviceMetadata? metadata) {
  if (metadata == null) return null;
  return {
    'implementation': metadata.implementation.name,
    'transportType': metadata.transportType.name,
  };
}

RetainedDeviceMetadata? _optionalMetadataFromJson(Object? json, String field) {
  if (json == null) return null;
  if (json is! Map<String, dynamic>) {
    throw FormatException('journal field "$field" must be a JSON object');
  }
  const keys = {'implementation', 'transportType'};
  _rejectUnknownKeys(json, keys, 'journal field "$field"');
  _requireKeys(json, keys, 'journal field "$field"');
  return RetainedDeviceMetadata(
    implementation: _enumByName(
      DeviceImplementation.values,
      json['implementation'],
      '$field implementation',
    ),
    transportType: _enumByName(
      TransportType.values,
      json['transportType'],
      '$field transport',
    ),
  );
}

String? _selectionMetadataInconsistency({
  required String? preferredMachineId,
  required RetainedDeviceMetadata? machineMetadata,
  required String? preferredScaleId,
  required RetainedDeviceMetadata? scaleMetadata,
}) {
  if ((preferredMachineId != null) != (machineMetadata != null)) {
    return 'journal machine reconnect metadata is required exactly for a '
        'concrete preferred machine';
  }
  final concreteScale =
      preferredScaleId != null && preferredScaleId != usbHdsScalePreference;
  if (concreteScale != (scaleMetadata != null)) {
    return 'journal scale reconnect metadata is required exactly for a '
        'concrete preferred scale';
  }
  return null;
}

bool _isBundledAssetKey(String value) {
  if (!value.startsWith(_bundledSkinAssetPrefix)) return false;
  if (!value.endsWith(_bundledSkinArchiveSuffix)) return false;
  final sourceId = value.substring(
    _bundledSkinAssetPrefix.length,
    value.length - _bundledSkinArchiveSuffix.length,
  );
  if (sourceId.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
    return false;
  }
  return isSafePathComponent(sourceId);
}

void _requireManagedSkinId(String value) {
  if (!isManagedSkinIdentifier(value)) {
    throw FormatException(
      'journal field "skinId" is not a managed skin identifier: "$value"',
    );
  }
}

void _requireManagedSkinManifestId(String value) {
  if (!isManagedSkinIdentifier(value)) {
    throw FormatException(
      'journal field "manifestId" is not a managed skin identifier: '
      '"$value"',
    );
  }
}

String _requireBundledAssetKey(Object? value) {
  final key = _requireNonEmptyString(value, 'packageId');
  if (!_isBundledAssetKey(key)) {
    throw FormatException(
      'journal field "packageId" is not a bundled asset key: "$key"',
    );
  }
  return key;
}

T _enumByName<T extends Enum>(List<T> values, Object? name, String label) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw FormatException('unknown journal $label "$name"');
}
