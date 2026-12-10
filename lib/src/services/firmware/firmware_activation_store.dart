// ignore_for_file: prefer_initializing_formals

/// Durable, machine-scoped firmware activation evidence.
///
/// One bounded, versioned JSON record in a fixed app-support directory holds
/// the pinned candidate identity of each firmware operation, whether its
/// transfer intent was recorded and when, whether its transfer is known to be
/// staged and when that was reported, and whether a fresh readback verified that
/// exact operation as active. It stores digests, a numeric build, an opaque
/// machine identity and operation identifiers only: never firmware bytes, never
/// a download location, never a credential, and never a free-form map.
///
/// The staged completion time is stored separately from the transfer intent time
/// and is only ever read from the store's injected clock at that transition. A
/// record written before that field existed stays readable; its completion time
/// is unknown, and it is never filled in from the intent time.
///
/// Dark and un-wired: no route, controller, device dispatch, schedule or reset
/// path reads or writes this store yet. A later slice records transfer intent
/// before an erase is dispatched, records staged completion only after the
/// transfer of that exact operation is reported, and records a verified
/// activation only when a separate reconciler has matched fresh readback
/// evidence to the exact staged operation. Nothing here infers an active
/// firmware from a build number, nothing here reads a machine, and a restart
/// resumes nothing.
///
/// A machine is only matched by its verified durable identity. Advertising
/// names, display models, families, builds and runtime transport generations are
/// never identity: evidence recorded without a durable identity is reachable by
/// operation identifier alone and can never match a machine across a restart.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// Schema version of the activation record envelope. Unknown versions are
/// reported as unsupported instead of parsed best-effort.
const int firmwareActivationSchemaVersion = 1;

/// Fixed app-support directory that owns the activation record.
const String firmwareActivationDirectoryName = 'firmware-activation';

/// Fixed durable record file name inside [firmwareActivationDirectoryName].
const String firmwareActivationFileName = 'activation-state.json';

/// Fixed staging sibling the record is written to before it is renamed.
const String firmwareActivationStagingFileName = 'activation-state.json.tmp';

/// Byte bound of the whole envelope, applied to reads and to writes.
const int firmwareActivationSnapshotMaxBytes = 64 * 1024;

/// Operation bound of the envelope. Evidence is never evicted to make room.
const int firmwareActivationMaxRecords = 8;

const int _maxOperationIdLength = 128;

const int _maxModelLength = 64;

const int _maxDurableMachineIdLength = 128;

/// Inclusive UTC millisecond bounds [DateTime] can represent. Evidence outside
/// them is rejected before a recorded time is constructed from it.
const int _maxRecordedAtMillis = 8640000000000000;

const int _minRecordedAtMillis = -8640000000000000;

const String _unknownSerialSentinel = '0';

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

final RegExp _commitPattern = RegExp(r'^[0-9a-f]{40}$');

/// Activation evidence states this slice can record.
///
/// [transferIntent] is durable before an erase is dispatched and is not a claim
/// that a transfer happened: a process that died between a completed transfer
/// and the staged record leaves this state, so the transfer outcome is unknown.
/// [staged] is only recorded when the transfer of the exact operation is
/// reported complete, together with the time that completion was recorded, and
/// still says nothing about the firmware that is running.
/// [verifiedActive] is terminal and is only recorded for an exact staged
/// operation whose fresh post-transfer readback matched the pinned candidate; it
/// is durable evidence that such a readback was observed once, not a claim that
/// the machine is running that firmware now.
enum FirmwareActivationState {
  transferIntent('transfer_intent'),
  staged('staged'),
  verifiedActive('verified_active');

  const FirmwareActivationState(this.wireName);

  final String wireName;

  static FirmwareActivationState? tryParse(String value) {
    for (final state in values) {
      if (state.wireName == value) return state;
    }
    return null;
  }
}

/// The machine an operation targets.
///
/// [durableMachineId] is the opaque identity a machine itself reports and that
/// is stable across restart. [model] is reported evidence only and never
/// participates in matching.
final class FirmwareActivationTarget {
  FirmwareActivationTarget({
    required FirmwareReleaseFamily family,
    required String model,
    String? durableMachineId,
  }) : this._(
         family: family,
         model: _requireModel(model),
         durableMachineId: _requireDurableMachineId(durableMachineId),
       );

  const FirmwareActivationTarget._({
    required this.family,
    required this.model,
    required this.durableMachineId,
  });

  static const Set<String> _keys = {'family', 'model', 'durableMachineId'};

  final FirmwareReleaseFamily family;
  final String model;
  final String? durableMachineId;

  bool get hasDurableIdentity => durableMachineId != null;

  Map<String, Object?> toJson() => {
    'family': family.wireName,
    'model': model,
    'durableMachineId': durableMachineId,
  };

  static FirmwareActivationTarget fromJson(Object? json) {
    final object = _requireJsonObject(json, 'target', _keys);
    final familyName = _requireString(object, 'family', 'target');
    final family = FirmwareReleaseFamily.tryParse(familyName);
    if (family == null) {
      throw const FormatException(
        'target.family is not a supported machine family',
      );
    }
    final durable = object['durableMachineId'];
    return FirmwareActivationTarget(
      family: family,
      model: _requireString(object, 'model', 'target'),
      durableMachineId: durable == null
          ? null
          : _requireString(object, 'durableMachineId', 'target'),
    );
  }
}

/// Immutable identity of the one candidate an operation is pinned to.
///
/// The release tag carries the release version, [expectedBuild] is the
/// installed build the manifest states for it, and [sourceCommit] is the source
/// revision the image was built from. They are three separate values and are
/// never substituted for one another.
final class FirmwareActivationPin {
  FirmwareActivationPin._({
    required this.releaseTag,
    required this.releaseId,
    required this.descriptorAssetId,
    required this.archiveAssetId,
    required this.expectedBuild,
    required this.descriptorByteLength,
    required this.descriptorSha256,
    required this.archiveSha256,
    required this.imageSha256,
    required this.sourceCommit,
    required FirmwareReleaseTag tag,
  }) : _tag = tag;

  /// Pinned evidence of [candidate], validated exactly like a reloaded record.
  ///
  /// A candidate whose repository, release tag, or archive size and digest
  /// disagree with the descriptor it carries is refused, so a pin can never
  /// describe two different releases at once.
  factory FirmwareActivationPin.fromCandidate(
    FirmwareReleaseCandidate candidate,
  ) {
    final descriptor = candidate.descriptor;
    if (candidate.repository != firmwareReleaseRepository) {
      throw FormatException(
        'candidate repository "${candidate.repository}" is not the firmware '
        'release repository',
      );
    }
    if (candidate.releaseTag != descriptor.releaseTag) {
      throw FormatException(
        'candidate release tag "${candidate.releaseTag}" disagrees with '
        'descriptor release tag "${descriptor.releaseTag}"',
      );
    }
    if (candidate.archiveSha256 != descriptor.archive.sha256 ||
        candidate.archiveByteLength != descriptor.archive.byteLength) {
      throw const FormatException(
        'candidate archive size and digest disagree with the descriptor '
        'archive',
      );
    }
    return FirmwareActivationPin.fromJson(<String, Object?>{
      'releaseTag': candidate.releaseTag,
      'releaseId': candidate.releaseId,
      'descriptorAssetId': candidate.descriptorAssetId,
      'archiveAssetId': candidate.archiveAssetId,
      'expectedBuild': descriptor.manifest.artifact.build,
      'descriptorByteLength': candidate.descriptorByteLength,
      'descriptorSha256': candidate.descriptorSha256,
      'archiveSha256': descriptor.archive.sha256,
      'imageSha256': descriptor.manifest.artifact.sha256,
      'sourceCommit': descriptor.manifest.artifact.source.commit,
    });
  }

  static const Set<String> _keys = {
    'releaseTag',
    'releaseId',
    'descriptorAssetId',
    'archiveAssetId',
    'expectedBuild',
    'descriptorByteLength',
    'descriptorSha256',
    'archiveSha256',
    'imageSha256',
    'sourceCommit',
  };

  final String releaseTag;

  /// Host-assigned identities of the release and of the two assets the pin was
  /// built from, so a republished or re-uploaded candidate with unchanged
  /// digests and tag is still a different pinned candidate.
  final int releaseId;
  final int descriptorAssetId;
  final int archiveAssetId;

  final int expectedBuild;

  /// Size of the descriptor body the digests were taken from, so a later slice
  /// can refetch and compare it without trusting a new download.
  final int descriptorByteLength;

  final String descriptorSha256;
  final String archiveSha256;
  final String imageSha256;
  final String? sourceCommit;
  final FirmwareReleaseTag _tag;

  FirmwareReleaseFamily get family => _tag.family;

  FirmwareReleaseChannel get channel => _tag.channel;

  FirmwareReleaseVersion get releaseVersion => _tag.releaseVersion;

  Map<String, Object?> toJson() => {
    'releaseTag': releaseTag,
    'releaseId': releaseId,
    'descriptorAssetId': descriptorAssetId,
    'archiveAssetId': archiveAssetId,
    'expectedBuild': expectedBuild,
    'descriptorByteLength': descriptorByteLength,
    'descriptorSha256': descriptorSha256,
    'archiveSha256': archiveSha256,
    'imageSha256': imageSha256,
    'sourceCommit': sourceCommit,
  };

  static FirmwareActivationPin fromJson(Object? json) {
    final object = _requireJsonObject(json, 'pin', _keys);
    final releaseTag = _requireString(object, 'releaseTag', 'pin');
    final tag = FirmwareReleaseTag.parse(releaseTag);
    final expectedBuild = _requirePositiveInt(object, 'expectedBuild', 'pin');
    final descriptorByteLength = _requirePositiveInt(
      object,
      'descriptorByteLength',
      'pin',
    );
    final sourceCommit = object['sourceCommit'];
    if (sourceCommit != null &&
        (sourceCommit is! String || !_commitPattern.hasMatch(sourceCommit))) {
      throw const FormatException(
        'pin.sourceCommit must be a full lowercase source commit',
      );
    }
    return FirmwareActivationPin._(
      releaseTag: releaseTag,
      releaseId: _requirePositiveInt(object, 'releaseId', 'pin'),
      descriptorAssetId: _requirePositiveInt(
        object,
        'descriptorAssetId',
        'pin',
      ),
      archiveAssetId: _requirePositiveInt(object, 'archiveAssetId', 'pin'),
      expectedBuild: expectedBuild,
      descriptorByteLength: descriptorByteLength,
      descriptorSha256: _requireSha256(object, 'descriptorSha256', 'pin'),
      archiveSha256: _requireSha256(object, 'archiveSha256', 'pin'),
      imageSha256: _requireSha256(object, 'imageSha256', 'pin'),
      sourceCommit: sourceCommit as String?,
      tag: tag,
    );
  }
}

/// One firmware operation's durable evidence.
///
/// [recordedAt] is when the transfer intent was recorded, before any erase could
/// be dispatched. [stagedAt] is when the transfer of this exact operation was
/// reported complete, stamped from the store's clock at that transition, and is
/// the only time evidence can be placed after. It is null for a transfer intent
/// and for a record written before this field existed, in which case the
/// completion time is unknown rather than the intent time.
final class FirmwareActivationRecord {
  FirmwareActivationRecord({
    required this.operationId,
    required this.target,
    required this.pin,
    required this.state,
    required DateTime recordedAt,
    DateTime? stagedAt,
  }) : recordedAt = recordedAt.toUtc(),
       stagedAt = stagedAt?.toUtc() {
    _requireOperationId(operationId);
    _requireFamilyAgreement(target, pin);
    if (recordedAt.millisecondsSinceEpoch <= 0) {
      throw const FormatException('recorded time must be after the Unix epoch');
    }
    final staged = this.stagedAt;
    if (staged == null) return;
    if (state == FirmwareActivationState.transferIntent) {
      throw const FormatException(
        'a transfer intent cannot carry a time at which its transfer was '
        'reported',
      );
    }
    if (staged.millisecondsSinceEpoch < recordedAt.millisecondsSinceEpoch) {
      throw const FormatException(
        'the reported transfer time must not precede the recorded intent time',
      );
    }
  }

  static const Set<String> _requiredKeys = {
    'operationId',
    'recordedAtMillis',
    'target',
    'pin',
    'state',
  };

  /// Absent in a record written before the reported transfer time was stored.
  static const Set<String> _optionalKeys = {'stagedAtMillis'};

  final String operationId;
  final FirmwareActivationTarget target;
  final FirmwareActivationPin pin;
  final FirmwareActivationState state;

  /// When this operation's transfer intent was recorded.
  final DateTime recordedAt;

  /// When this operation's transfer was reported complete, or null when that
  /// time is unknown.
  final DateTime? stagedAt;

  int get recordedAtMillis => recordedAt.millisecondsSinceEpoch;

  int? get stagedAtMillis => stagedAt?.millisecondsSinceEpoch;

  FirmwareActivationRecord withStagedAt(DateTime completionTime) =>
      FirmwareActivationRecord(
        operationId: operationId,
        target: target,
        pin: pin,
        state: FirmwareActivationState.staged,
        recordedAt: recordedAt,
        stagedAt: completionTime,
      );

  FirmwareActivationRecord asVerifiedActive() => FirmwareActivationRecord(
    operationId: operationId,
    target: target,
    pin: pin,
    state: FirmwareActivationState.verifiedActive,
    recordedAt: recordedAt,
    stagedAt: stagedAt,
  );

  Map<String, Object?> toJson() => {
    'operationId': operationId,
    'recordedAtMillis': recordedAtMillis,
    'stagedAtMillis': stagedAtMillis,
    'target': target.toJson(),
    'pin': pin.toJson(),
    'state': state.wireName,
  };

  static FirmwareActivationRecord fromJson(Object? json) {
    final object = _requireJsonObject(
      json,
      'record',
      _requiredKeys,
      optionalKeys: _optionalKeys,
    );
    final recordedAtMillis = _requireRecordedAtMillis(
      object,
      'recordedAtMillis',
    );
    final stateName = _requireString(object, 'state', 'record');
    final state = FirmwareActivationState.tryParse(stateName);
    if (state == null) {
      throw const FormatException('record.state is not a supported state');
    }
    final stagedAtMillis = object['stagedAtMillis'] == null
        ? null
        : _requireRecordedAtMillis(object, 'stagedAtMillis');
    return FirmwareActivationRecord(
      operationId: _requireString(object, 'operationId', 'record'),
      target: FirmwareActivationTarget.fromJson(object['target']),
      pin: FirmwareActivationPin.fromJson(object['pin']),
      state: state,
      recordedAt: DateTime.fromMillisecondsSinceEpoch(
        recordedAtMillis,
        isUtc: true,
      ),
      stagedAt: stagedAtMillis == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(stagedAtMillis, isUtc: true),
    );
  }
}

/// Outcome of a scoped lookup.
sealed class FirmwareActivationLookup {
  const FirmwareActivationLookup();
}

/// No evidence matches the scope that was asked for.
final class FirmwareActivationMissing extends FirmwareActivationLookup {
  const FirmwareActivationMissing();
}

/// The matching durable record.
final class FirmwareActivationFound extends FirmwareActivationLookup {
  const FirmwareActivationFound(this.record);

  final FirmwareActivationRecord record;
}

/// The record exists but cannot be interpreted. It is never treated as absent.
final class FirmwareActivationUnreadable extends FirmwareActivationLookup {
  const FirmwareActivationUnreadable(this.problem, this.detail);

  final FirmwareActivationSnapshotProblem problem;
  final String detail;
}

/// Why a stored activation record could not be read.
enum FirmwareActivationSnapshotProblem {
  pathUnavailable('path_unavailable'),
  readFailed('read_failed'),
  oversized('oversized'),
  unsupportedVersion('unsupported_version'),
  malformed('malformed');

  const FirmwareActivationSnapshotProblem(this.code);

  final String code;
}

/// Why a mutation was refused or could not be stored.
enum FirmwareActivationWriteRejection {
  pendingRecordConflict('pending_record_conflict'),
  operationConflict('operation_conflict'),
  recordLimitReached('record_limit_reached'),
  familyMismatch('family_mismatch'),
  unknownOperation('unknown_operation'),
  notStaged('not_staged'),
  notReleasable('not_releasable'),
  targetMismatch('target_mismatch'),
  pinnedCandidateMismatch('pinned_candidate_mismatch'),
  stagedTimeNotAdvancing('staged_time_not_advancing'),
  stagedTimeMismatch('staged_time_mismatch'),
  snapshotUnreadable('snapshot_unreadable'),
  writeFailed('write_failed'),
  writeIndeterminate('write_indeterminate');

  const FirmwareActivationWriteRejection(this.code);

  final String code;
}

/// A refused mutation or a storage failure. The previous durable evidence is
/// intact for every rejection except an indeterminate write.
final class FirmwareActivationWriteException implements Exception {
  const FirmwareActivationWriteException(this.rejection, this.message);

  final FirmwareActivationWriteRejection rejection;
  final String message;

  @override
  String toString() =>
      'FirmwareActivationWriteException(${rejection.code}): $message';
}

/// A storage failure whose durable outcome is unknown: the previous evidence,
/// the requested evidence and an unreadable record are all still possible.
final class FirmwareActivationIndeterminateWriteException
    extends FirmwareActivationWriteException {
  const FirmwareActivationIndeterminateWriteException(String message)
    : super(FirmwareActivationWriteRejection.writeIndeterminate, message);
}

/// Filesystem seam of [FirmwareActivationStore].
///
/// Production uses [IoFirmwareActivationFileOperations]; tests inject staging
/// write, flush, rename and delete faults at the exact boundary the store
/// depends on.
abstract interface class FirmwareActivationFileOperations {
  void createDirectorySync(String path);

  /// Type of the entity at [path] without following a link, so the store
  /// decides on the object it owns rather than on a link's destination.
  FileSystemEntityType typeSync(String path);

  Uint8List readBytesBoundedSync(String path, {required int maxBytes});

  /// Creates [path] exclusively, writes it and flushes it before returning. An
  /// entity that already exists there must be refused instead of truncated.
  void writeStagedSync(String path, List<int> bytes);

  void renameSync(String from, String to);
  void deleteSync(String path);
}

/// A bounded read that refused a file longer than [maxBytes].
final class FirmwareActivationReadBoundExceeded extends FileSystemException {
  FirmwareActivationReadBoundExceeded(String path, this.maxBytes)
    : super('file exceeds the $maxBytes byte read bound', path);

  final int maxBytes;
}

final class IoFirmwareActivationFileOperations
    implements FirmwareActivationFileOperations {
  const IoFirmwareActivationFileOperations();

  @override
  void createDirectorySync(String path) =>
      Directory(path).createSync(recursive: true);

  @override
  FileSystemEntityType typeSync(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) {
    final handle = File(path).openSync();
    try {
      final available = handle.lengthSync();
      if (available > maxBytes) {
        throw FirmwareActivationReadBoundExceeded(path, maxBytes);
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
  void writeStagedSync(String path, List<int> bytes) {
    final staged = File(path)..createSync(exclusive: true);
    final handle = staged.openSync(mode: FileMode.writeOnly);
    try {
      handle.writeFromSync(bytes);
      handle.flushSync();
    } finally {
      handle.closeSync();
    }
  }

  @override
  void renameSync(String from, String to) => File(from).renameSync(to);

  @override
  void deleteSync(String path) => File(path).deleteSync();
}

/// Stores one bounded activation record per firmware operation.
///
/// The file location is fixed: [supportRoot] is the app-support directory and
/// the store derives its own directory name, record name and staging name from
/// it, so no caller-supplied file name, device path or identity becomes a path.
///
/// One app process owns [supportRoot]: the store takes no inter-process lock and
/// makes no cross-process ordering claim. What it does guarantee is that its own
/// directory, record and staging paths are only ever used as a directory, a
/// regular file and a regular file. A link, a directory or any other entity at
/// one of those paths is reported and left untouched rather than followed,
/// opened or renamed over.
final class FirmwareActivationStore {
  FirmwareActivationStore({
    required String supportRoot,
    FirmwareActivationFileOperations operations =
        const IoFirmwareActivationFileOperations(),
    DateTime Function()? now,
  }) : _directoryPath = p.join(supportRoot, firmwareActivationDirectoryName),
       _stateFilePath = p.join(
         supportRoot,
         firmwareActivationDirectoryName,
         firmwareActivationFileName,
       ),
       _stagingFilePath = p.join(
         supportRoot,
         firmwareActivationDirectoryName,
         firmwareActivationStagingFileName,
       ),
       _operations = operations,
       _now = now ?? DateTime.now {
    if (supportRoot.isEmpty) {
      throw ArgumentError.value(
        supportRoot,
        'supportRoot',
        'must be a non-empty app-support path',
      );
    }
  }

  final String _directoryPath;
  final String _stateFilePath;
  final String _stagingFilePath;
  final FirmwareActivationFileOperations _operations;
  final DateTime Function() _now;

  /// The fixed durable record path this store owns.
  String get stateFilePath => _stateFilePath;

  /// Evidence for the machine [target] identifies by its durable identity.
  ///
  /// A target without a durable identity never matches, and is answered as
  /// missing even when a record for the same family and model exists. A record
  /// whose reported model differs from [target]'s is a positive known
  /// mismatch and is not presented as evidence about that machine, while its
  /// durable identity stays reserved: a second operation for it is refused
  /// rather than allowed to overwrite the pending record.
  FirmwareActivationLookup readForTarget(FirmwareActivationTarget target) {
    final read = _readSnapshot();
    switch (read) {
      case _SnapshotUnreadableRead(:final problem, :final detail):
        return FirmwareActivationUnreadable(problem, detail);
      case _SnapshotAbsentRead():
        return const FirmwareActivationMissing();
      case _SnapshotPresentRead(:final snapshot):
        if (!target.hasDurableIdentity) {
          return const FirmwareActivationMissing();
        }
        for (final record in snapshot.records) {
          if (record.target.family != target.family) continue;
          if (record.target.durableMachineId != target.durableMachineId) {
            continue;
          }
          if (record.target.model != target.model) continue;
          return FirmwareActivationFound(record);
        }
        return const FirmwareActivationMissing();
    }
  }

  /// Evidence recorded for exactly [operationId], including evidence that has
  /// no durable machine identity.
  FirmwareActivationLookup readForOperation(String operationId) {
    _requireOperationId(operationId);
    final read = _readSnapshot();
    switch (read) {
      case _SnapshotUnreadableRead(:final problem, :final detail):
        return FirmwareActivationUnreadable(problem, detail);
      case _SnapshotAbsentRead():
        return const FirmwareActivationMissing();
      case _SnapshotPresentRead(:final snapshot):
        final record = _findByOperation(snapshot, operationId);
        return record == null
            ? const FirmwareActivationMissing()
            : FirmwareActivationFound(record);
    }
  }

  /// Records the pinned candidate of [operationId] before any erase dispatch.
  ///
  /// An identical duplicate is a no-op. A different or stale mutation for the
  /// same operation is refused instead of overwriting that evidence. A second
  /// operation for a machine that already holds a transfer intent or staged
  /// evidence is refused too, because that evidence may describe a machine that
  /// was already erased or whose transfer outcome is unknown. A machine whose
  /// only recorded evidence is a terminal verified activation is the exception:
  /// that exact known target may start a new operation, which supersedes that
  /// one terminal record and leaves every other machine's evidence as it was.
  void recordTransferIntent({
    required String operationId,
    required FirmwareActivationTarget target,
    required FirmwareActivationPin pin,
  }) {
    _requireOperationId(operationId);
    _requireSameFamily(target, pin);
    final snapshot = _requireReadableSnapshot();
    final existing = _findByOperation(snapshot, operationId);
    if (existing != null) {
      if (_evidenceKey(existing.target, existing.pin, existing.state) ==
          _evidenceKey(target, pin, FirmwareActivationState.transferIntent)) {
        return;
      }
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.operationConflict,
        'this operation is already recorded with different activation evidence',
      );
    }
    final supersededIndex = target.hasDurableIdentity
        ? _indexByTarget(snapshot, target)
        : -1;
    if (supersededIndex >= 0) {
      final superseded = snapshot.records[supersededIndex];
      if (superseded.state != FirmwareActivationState.verifiedActive) {
        throw const FirmwareActivationWriteException(
          FirmwareActivationWriteRejection.pendingRecordConflict,
          'another firmware operation holds pending or unreported activation '
          'evidence for this machine',
        );
      }
      if (!_sameTargetEvidence(superseded.target, target)) {
        throw const FirmwareActivationWriteException(
          FirmwareActivationWriteRejection.targetMismatch,
          'the terminal activation evidence belongs to a different target',
        );
      }
    } else if (snapshot.records.length >= firmwareActivationMaxRecords) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.recordLimitReached,
        'the activation record already holds $firmwareActivationMaxRecords '
        'operations',
      );
    }
    final records = [...snapshot.records];
    if (supersededIndex >= 0) records.removeAt(supersededIndex);
    records.add(
      FirmwareActivationRecord(
        operationId: operationId,
        target: target,
        pin: pin,
        state: FirmwareActivationState.transferIntent,
        recordedAt: _now(),
      ),
    );
    _publish(_Snapshot(records), snapshot);
  }

  /// Records that the transfer of the exact recorded operation completed, at the
  /// time the store's clock reports for that transition.
  ///
  /// Requires the recorded intent of [operationId], the same target evidence
  /// and the same pinned candidate; anything else is refused. An identical
  /// duplicate is a no-op, while terminal evidence of an already verified
  /// operation is never moved back to staged. A clock that reports a completion
  /// time before the recorded intent time is refused rather than stored, so the
  /// two times stay ordered and the previous evidence is untouched. This still
  /// claims nothing about the running firmware.
  void recordStaged({
    required String operationId,
    required FirmwareActivationTarget target,
    required FirmwareActivationPin pin,
  }) {
    _requireOperationId(operationId);
    _requireSameFamily(target, pin);
    final snapshot = _requireReadableSnapshot();
    final index = _indexByOperation(snapshot, operationId);
    if (index < 0) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.unknownOperation,
        'no transfer intent is recorded for this operation',
      );
    }
    final existing = snapshot.records[index];
    if (!_sameTargetEvidence(existing.target, target)) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.targetMismatch,
        'this operation is recorded for a different target machine',
      );
    }
    if (!_samePinEvidence(existing.pin, pin)) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.pinnedCandidateMismatch,
        'this operation is pinned to a different candidate',
      );
    }
    switch (existing.state) {
      case FirmwareActivationState.transferIntent:
        break;
      case FirmwareActivationState.staged:
        return;
      case FirmwareActivationState.verifiedActive:
        throw const FirmwareActivationWriteException(
          FirmwareActivationWriteRejection.operationConflict,
          'this operation already records a verified activation',
        );
    }
    final stagedAt = _now();
    if (stagedAt.millisecondsSinceEpoch < existing.recordedAtMillis) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.stagedTimeNotAdvancing,
        'the clock reports a completion time before the recorded transfer '
        'intent of this operation, so no ordered completion time is recorded',
      );
    }
    final records = [...snapshot.records];
    records[index] = existing.withStagedAt(stagedAt);
    _publish(_Snapshot(records), snapshot);
  }

  /// Records that fresh readback evidence verified the exact staged operation as
  /// active.
  ///
  /// Requires the staged evidence of [operationId], the same target evidence and
  /// the same pinned candidate; a transfer intent is refused because its
  /// transfer outcome is unknown, and the terminal state is never reached from
  /// it. An identical duplicate is a no-op, and terminal evidence cannot be
  /// moved back to staged, replaced by another candidate or released. This
  /// function records a decision a separate reconciler made from evidence it
  /// verified; the store itself never reads a machine.
  ///
  /// [expectedStagedAt], when given, is the time at which the caller read this
  /// operation as staged. A record staged at another time is refused rather than
  /// promoted, because the caller's evidence describes a transfer this record no
  /// longer describes.
  void recordVerifiedActive({
    required String operationId,
    required FirmwareActivationTarget target,
    required FirmwareActivationPin pin,
    DateTime? expectedStagedAt,
  }) {
    _requireOperationId(operationId);
    _requireSameFamily(target, pin);
    final snapshot = _requireReadableSnapshot();
    final index = _indexByOperation(snapshot, operationId);
    if (index < 0) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.unknownOperation,
        'no activation evidence is recorded for this operation',
      );
    }
    final existing = snapshot.records[index];
    if (!_sameTargetEvidence(existing.target, target)) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.targetMismatch,
        'this operation is recorded for a different target machine',
      );
    }
    if (!_samePinEvidence(existing.pin, pin)) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.pinnedCandidateMismatch,
        'this operation is pinned to a different candidate',
      );
    }
    switch (existing.state) {
      case FirmwareActivationState.transferIntent:
        throw const FirmwareActivationWriteException(
          FirmwareActivationWriteRejection.notStaged,
          'the transfer of this operation was never reported complete, so its '
          'outcome is unknown and it cannot be verified active',
        );
      case FirmwareActivationState.verifiedActive:
        return;
      case FirmwareActivationState.staged:
        if (expectedStagedAt != null &&
            existing.stagedAtMillis !=
                expectedStagedAt.millisecondsSinceEpoch) {
          throw const FirmwareActivationWriteException(
            FirmwareActivationWriteRejection.stagedTimeMismatch,
            'this operation is recorded as staged at another time than the '
            'staged record the caller verified, so no terminal outcome is '
            'stored for it',
          );
        }
        final records = [...snapshot.records];
        records[index] = existing.asVerifiedActive();
        _publish(_Snapshot(records), snapshot);
    }
  }

  /// Releases the exact pre-erase transfer intent of [operationId].
  ///
  /// This deletion exists for one proven outcome: the transfer of that operation
  /// failed or was cancelled before any erase could have been dispatched, so the
  /// machine is untouched and the operation will never be resumed. A staged or
  /// verified operation is refused because its evidence may describe a machine
  /// that was already erased, and a target or pinned candidate that differs from
  /// the recorded one is refused because it is not this operation's intent. Every
  /// other record is preserved byte for byte, including another machine's pending
  /// evidence. A released operation is no longer recorded, so a repeated release
  /// is refused instead of silently succeeding.
  void releaseTransferIntent({
    required String operationId,
    required FirmwareActivationTarget target,
    required FirmwareActivationPin pin,
  }) {
    _requireOperationId(operationId);
    _requireSameFamily(target, pin);
    final snapshot = _requireReadableSnapshot();
    final index = _indexByOperation(snapshot, operationId);
    if (index < 0) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.unknownOperation,
        'no activation evidence is recorded for this operation',
      );
    }
    final existing = snapshot.records[index];
    if (!_sameTargetEvidence(existing.target, target)) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.targetMismatch,
        'this operation is recorded for a different target machine',
      );
    }
    if (!_samePinEvidence(existing.pin, pin)) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.pinnedCandidateMismatch,
        'this operation is pinned to a different candidate',
      );
    }
    if (existing.state != FirmwareActivationState.transferIntent) {
      throw FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.notReleasable,
        'this operation is recorded as ${existing.state.wireName}, so its '
        'transfer outcome is not a proven pre-erase outcome and its evidence is '
        'kept',
      );
    }
    final records = [...snapshot.records]..removeAt(index);
    _publish(_Snapshot(records), snapshot);
  }

  _Snapshot _requireReadableSnapshot() {
    switch (_readSnapshot()) {
      case _SnapshotAbsentRead():
        return _Snapshot(const []);
      case _SnapshotPresentRead(:final snapshot):
        return snapshot;
      case _SnapshotUnreadableRead(:final problem, :final detail):
        throw FirmwareActivationWriteException(
          FirmwareActivationWriteRejection.snapshotUnreadable,
          'the recorded activation evidence is unreadable '
          '(${problem.code}: $detail); refusing to overwrite it',
        );
    }
  }

  _SnapshotRead _readSnapshot() {
    final directoryType = _operations.typeSync(_directoryPath);
    if (directoryType == FileSystemEntityType.notFound) {
      return const _SnapshotAbsentRead();
    }
    if (directoryType != FileSystemEntityType.directory) {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.pathUnavailable,
        'the activation directory is not a directory this store owns',
      );
    }
    final type = _operations.typeSync(_stateFilePath);
    if (type == FileSystemEntityType.notFound) {
      return const _SnapshotAbsentRead();
    }
    if (type != FileSystemEntityType.file) {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.pathUnavailable,
        'the activation record path is not a regular file',
      );
    }
    final Uint8List bytes;
    try {
      bytes = _operations.readBytesBoundedSync(
        _stateFilePath,
        maxBytes: firmwareActivationSnapshotMaxBytes,
      );
    } on FirmwareActivationReadBoundExceeded {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.oversized,
        'the activation record is longer than the '
        '$firmwareActivationSnapshotMaxBytes byte bound',
      );
    } on FileSystemException {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.readFailed,
        'the activation record could not be read',
      );
    }
    final String raw;
    try {
      raw = utf8.decode(bytes);
    } on FormatException {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.malformed,
        'the activation record is not valid UTF-8',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.malformed,
        'the activation record is not valid JSON',
      );
    }
    if (decoded is! Map) {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.malformed,
        'the activation record is not a JSON object',
      );
    }
    final version = decoded['schemaVersion'];
    if (version is! int) {
      return const _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.malformed,
        'the activation record has no integer schema version',
      );
    }
    if (version != firmwareActivationSchemaVersion) {
      return _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.unsupportedVersion,
        'activation record schema version $version is not supported '
        '(supported: $firmwareActivationSchemaVersion)',
      );
    }
    try {
      return _SnapshotPresentRead(_Snapshot.fromJson(decoded));
    } on FormatException catch (error) {
      return _SnapshotUnreadableRead(
        FirmwareActivationSnapshotProblem.malformed,
        error.message,
      );
    }
  }

  /// Stages [next] beside the record and renames it over the previous one.
  ///
  /// The staging file is fully written and flushed before the rename, reads
  /// never consult it, and a failed write is classified against the durable
  /// state so a caller is told whether the previous evidence survived. Every
  /// path the store owns is checked without following links first: a foreign
  /// object at the directory, record or staging path is refused before anything
  /// is opened, truncated or replaced.
  void _publish(_Snapshot next, _Snapshot previous) {
    final payload = utf8.encode(next.encode());
    if (payload.length > firmwareActivationSnapshotMaxBytes) {
      throw FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.writeFailed,
        'the activation record would be ${payload.length} bytes, beyond the '
        '$firmwareActivationSnapshotMaxBytes byte bound',
      );
    }
    final directoryType = _operations.typeSync(_directoryPath);
    if (directoryType != FileSystemEntityType.notFound &&
        directoryType != FileSystemEntityType.directory) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.writeFailed,
        'the activation directory is not a directory this store owns',
      );
    }
    if (!_tryPublish(payload)) {
      _discardStaging();
      switch (_observeOutcome(next, previous)) {
        case _WriteOutcome.committed:
          return;
        case _WriteOutcome.rejected:
          throw const FirmwareActivationWriteException(
            FirmwareActivationWriteRejection.writeFailed,
            'the activation record could not be written',
          );
        case _WriteOutcome.indeterminate:
          throw const FirmwareActivationIndeterminateWriteException(
            'the activation record write outcome is unknown',
          );
      }
    }
  }

  /// Whether the staged write and its replacement rename both completed.
  bool _tryPublish(List<int> payload) {
    try {
      _operations.createDirectorySync(_directoryPath);
      _discardForeignStaging();
      _requireRegularFileOrAbsent(
        _stateFilePath,
        'the activation record path is not a regular file',
      );
      _operations.writeStagedSync(_stagingFilePath, payload);
      _operations.renameSync(_stagingFilePath, _stateFilePath);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Removes a staging file this store left behind by an interrupted write, and
  /// refuses anything else at the staging path without touching it.
  void _discardForeignStaging() {
    final type = _operations.typeSync(_stagingFilePath);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.writeFailed,
        'the activation staging path is not a regular file',
      );
    }
    try {
      _operations.deleteSync(_stagingFilePath);
    } on FileSystemException {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.writeFailed,
        'the activation staging record could not be replaced',
      );
    }
  }

  void _requireRegularFileOrAbsent(String path, String problem) {
    final type = _operations.typeSync(path);
    if (type == FileSystemEntityType.file ||
        type == FileSystemEntityType.notFound) {
      return;
    }
    throw FirmwareActivationWriteException(
      FirmwareActivationWriteRejection.writeFailed,
      problem,
    );
  }

  /// Only the intended evidence is a commit, and only the evidence captured
  /// before staging is a clean rejection. Anything else is indeterminate.
  _WriteOutcome _observeOutcome(_Snapshot intended, _Snapshot previous) {
    switch (_readSnapshot()) {
      case _SnapshotPresentRead(:final snapshot):
        if (snapshot.encode() == intended.encode()) {
          return _WriteOutcome.committed;
        }
        if (snapshot.encode() == previous.encode()) {
          return _WriteOutcome.rejected;
        }
        return _WriteOutcome.indeterminate;
      case _SnapshotAbsentRead():
        return previous.records.isEmpty
            ? _WriteOutcome.rejected
            : _WriteOutcome.indeterminate;
      case _SnapshotUnreadableRead():
        return _WriteOutcome.indeterminate;
    }
  }

  void _discardStaging() {
    if (_operations.typeSync(_stagingFilePath) != FileSystemEntityType.file) {
      return;
    }
    try {
      _operations.deleteSync(_stagingFilePath);
    } on FileSystemException {
      return;
    }
  }

  FirmwareActivationRecord? _findByOperation(
    _Snapshot snapshot,
    String operationId,
  ) {
    final index = _indexByOperation(snapshot, operationId);
    return index < 0 ? null : snapshot.records[index];
  }

  int _indexByOperation(_Snapshot snapshot, String operationId) {
    for (var index = 0; index < snapshot.records.length; index++) {
      if (snapshot.records[index].operationId == operationId) return index;
    }
    return -1;
  }

  int _indexByTarget(_Snapshot snapshot, FirmwareActivationTarget target) {
    for (var index = 0; index < snapshot.records.length; index++) {
      if (_sameDurableTarget(snapshot.records[index].target, target)) {
        return index;
      }
    }
    return -1;
  }

  void _requireSameFamily(
    FirmwareActivationTarget target,
    FirmwareActivationPin pin,
  ) {
    if (target.family != pin.family) {
      throw const FirmwareActivationWriteException(
        FirmwareActivationWriteRejection.familyMismatch,
        'the target machine family disagrees with the pinned release family',
      );
    }
  }
}

/// The complete durable envelope, ordered by operation identifier so equal
/// evidence always encodes to equal bytes.
final class _Snapshot {
  _Snapshot(List<FirmwareActivationRecord> records)
    : records = List<FirmwareActivationRecord>.unmodifiable(
        [
          ...records,
        ]..sort((left, right) => left.operationId.compareTo(right.operationId)),
      );

  static const Set<String> _keys = {'schemaVersion', 'records'};

  final List<FirmwareActivationRecord> records;

  static _Snapshot fromJson(Map<Object?, Object?> json) {
    final object = _requireJsonObject(json, 'activation record', _keys);
    final entries = object['records'];
    if (entries is! List) {
      throw const FormatException('activation record.records must be a list');
    }
    if (entries.length > firmwareActivationMaxRecords) {
      throw FormatException(
        'activation record holds ${entries.length} operations, above the '
        '$firmwareActivationMaxRecords operation bound',
      );
    }
    final records = <FirmwareActivationRecord>[];
    for (var index = 0; index < entries.length; index++) {
      final record = FirmwareActivationRecord.fromJson(entries[index]);
      for (final existing in records) {
        if (existing.operationId == record.operationId) {
          throw const FormatException(
            'activation record holds one operation more than once',
          );
        }
        if (_sameDurableTarget(existing.target, record.target)) {
          throw const FormatException(
            'activation record holds one machine more than once',
          );
        }
      }
      records.add(record);
    }
    return _Snapshot(records);
  }

  String encode() => jsonEncode(<String, Object?>{
    'schemaVersion': firmwareActivationSchemaVersion,
    'records': [for (final record in records) record.toJson()],
  });
}

sealed class _SnapshotRead {
  const _SnapshotRead();
}

final class _SnapshotAbsentRead extends _SnapshotRead {
  const _SnapshotAbsentRead();
}

final class _SnapshotPresentRead extends _SnapshotRead {
  const _SnapshotPresentRead(this.snapshot);

  final _Snapshot snapshot;
}

final class _SnapshotUnreadableRead extends _SnapshotRead {
  const _SnapshotUnreadableRead(this.problem, this.detail);

  final FirmwareActivationSnapshotProblem problem;
  final String detail;
}

enum _WriteOutcome { committed, rejected, indeterminate }

bool _sameDurableTarget(
  FirmwareActivationTarget left,
  FirmwareActivationTarget right,
) =>
    left.family == right.family &&
    left.durableMachineId != null &&
    left.durableMachineId == right.durableMachineId;

bool _sameTargetEvidence(
  FirmwareActivationTarget left,
  FirmwareActivationTarget right,
) =>
    left.family == right.family &&
    left.model == right.model &&
    left.durableMachineId == right.durableMachineId;

bool _samePinEvidence(
  FirmwareActivationPin left,
  FirmwareActivationPin right,
) => jsonEncode(left.toJson()) == jsonEncode(right.toJson());

String _evidenceKey(
  FirmwareActivationTarget target,
  FirmwareActivationPin pin,
  FirmwareActivationState state,
) => jsonEncode(<String, Object?>{
  'target': target.toJson(),
  'pin': pin.toJson(),
  'state': state.wireName,
});

void _requireOperationId(String operationId) {
  if (operationId.isEmpty) {
    throw const FormatException('operation id must be non-empty');
  }
  if (operationId.length > _maxOperationIdLength) {
    throw const FormatException(
      'operation id must be at most $_maxOperationIdLength characters',
    );
  }
  _requirePrintable(operationId, 'operation id');
}

void _requireFamilyAgreement(
  FirmwareActivationTarget target,
  FirmwareActivationPin pin,
) {
  if (target.family != pin.family) {
    throw const FormatException(
      'target family disagrees with the pinned release family',
    );
  }
}

String _requireModel(String model) {
  if (model.trim().isEmpty) {
    throw const FormatException('target.model must be non-empty');
  }
  if (model.length > _maxModelLength) {
    throw const FormatException(
      'target.model must be at most $_maxModelLength characters',
    );
  }
  _requirePrintable(model, 'target.model');
  return model;
}

String? _requireDurableMachineId(String? durableMachineId) {
  if (durableMachineId == null) return null;
  final reported = durableMachineId.trim();
  if (reported.isEmpty || reported == _unknownSerialSentinel) {
    throw const FormatException(
      'target.durableMachineId must be a reported machine identity; an absent '
      'identity is recorded as null, and the app\'s unknown-serial sentinel is '
      'not an identity',
    );
  }
  if (durableMachineId.length > _maxDurableMachineIdLength) {
    throw const FormatException(
      'target.durableMachineId must be at most '
      '$_maxDurableMachineIdLength characters',
    );
  }
  _requirePrintable(durableMachineId, 'target.durableMachineId');
  return durableMachineId;
}

void _requirePrintable(String value, String field) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) {
      throw FormatException('$field must not carry control characters');
    }
  }
}

Map<String, Object?> _requireJsonObject(
  Object? value,
  String path,
  Set<String> keys, {
  Set<String> optionalKeys = const {},
}) {
  if (value is! Map) {
    throw FormatException('$path must be a JSON object');
  }
  final object = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw FormatException('$path keys must be strings');
    }
    if (!keys.contains(key) && !optionalKeys.contains(key)) {
      throw FormatException('$path has unsupported field "$key"');
    }
    object[key] = entry.value;
  }
  for (final key in keys) {
    if (!object.containsKey(key)) {
      throw FormatException('$path is missing field "$key"');
    }
  }
  return object;
}

String _requireString(Map<String, Object?> object, String key, String path) {
  final value = object[key];
  if (value is! String) {
    throw FormatException('$path.$key must be a string');
  }
  return value;
}

int _requireInt(Map<String, Object?> object, String key, String path) {
  final value = object[key];
  if (value is! int) {
    throw FormatException('$path.$key must be an integer');
  }
  return value;
}

/// The recorded time as stored evidence, bounded before [DateTime] is built so
/// an unrepresentable value is malformed evidence rather than a thrown range
/// error that carries the stored value.
int _requireRecordedAtMillis(Map<String, Object?> object, String key) {
  final value = _requireInt(object, key, 'record');
  if (value < _minRecordedAtMillis || value > _maxRecordedAtMillis) {
    throw FormatException(
      'record.$key is outside the representable UTC millisecond range',
    );
  }
  return value;
}

int _requirePositiveInt(Map<String, Object?> object, String key, String path) {
  final value = _requireInt(object, key, path);
  if (value <= 0) {
    throw FormatException('$path.$key must be positive');
  }
  return value;
}

String _requireSha256(Map<String, Object?> object, String key, String path) {
  final value = _requireString(object, key, path);
  if (!_sha256Pattern.hasMatch(value)) {
    throw FormatException('$path.$key must be a SHA-256 digest');
  }
  return value;
}
