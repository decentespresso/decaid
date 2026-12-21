// ignore_for_file: prefer_initializing_formals

/// Reconciling one durable staged firmware operation against injected fresh
/// evidence, and recording the terminal outcome of exactly that operation.
///
/// No device read, transport, protocol, upload or producer artifact is defined
/// here: the readback and the expectation are already-normalized values an
/// injected adapter supplies, and freshness is an ordering claim about supplied
/// timestamps and the stored transfer completion time, not an observation this
/// library made.
library;

import 'dart:convert';

import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

/// Shortest source revision that is treated as identifying a commit. It is the
/// git abbreviation length, a property of the revision string alone, and says
/// nothing about how any machine reports one.
const int firmwareActivationMinRevisionLength = 7;

/// Longest source revision a readback or expectation may carry: a full SHA-1.
const int firmwareActivationMaxRevisionLength = 40;

const int _maxSessionIdLength = 128;

const int _maxModelLength = 64;

const int _maxDurableMachineIdLength = 128;

const int _maxReasonLength = 200;

/// The app's unknown-machine marker: a reported value that is not an identity.
const String _unknownModelMarker = 'Unknown';

/// The identity value the rest of the app uses for an unreported machine serial.
const String _unknownDurableIdentity = '0';

final RegExp _revisionPattern = RegExp(r'^[0-9a-f]{7,40}$');

/// When and from which connection a [FirmwareActivationReadback] was taken.
///
/// The three times are ordered facts about the app's own runtime, and only their
/// order relative to the durable staged record is used: a process that started
/// after the record is a restart, and a session that connected after it is a
/// post-transfer reconnect.
///
/// [connectionGeneration] is scoped to one app process. It is not an identity,
/// it is never persisted, and it is never compared with a stored generation,
/// because a restart renumbers connections.
final class FirmwareActivationObservation {
  FirmwareActivationObservation({
    required String sessionId,
    required int connectionGeneration,
    required DateTime processStartedAt,
    required DateTime sessionConnectedAt,
    required DateTime observedAt,
  }) : sessionId = _requireSessionId(sessionId),
       connectionGeneration = _requireGeneration(connectionGeneration),
       processStartedAt = _requireTime(processStartedAt, 'processStartedAt'),
       sessionConnectedAt = _requireTime(
         sessionConnectedAt,
         'sessionConnectedAt',
       ),
       observedAt = _requireTime(observedAt, 'observedAt') {
    if (this.sessionConnectedAt.isBefore(this.processStartedAt)) {
      throw ArgumentError.value(
        sessionConnectedAt,
        'sessionConnectedAt',
        'must not precede the process start it was observed in',
      );
    }
    if (this.observedAt.isBefore(this.sessionConnectedAt)) {
      throw ArgumentError.value(
        observedAt,
        'observedAt',
        'must not precede the session connection it was read from',
      );
    }
  }

  final String sessionId;
  final int connectionGeneration;
  final DateTime processStartedAt;
  final DateTime sessionConnectedAt;
  final DateTime observedAt;
}

/// Trusted recheck of the machine connection one readback was taken from.
///
/// An implementation comes from the injected evidence source together with the
/// readback, never from a request. [isLive] is read synchronously, so a caller
/// can recheck it after an awaited capture and again directly before a durable
/// write.
abstract interface class FirmwareActivationCaptureLease {
  /// Whether the session and connection generation the readback was observed on
  /// is still live.
  bool get isLive;
}

/// Whether [lease] still reports the connection its readback was taken from as
/// live.
///
/// A trusted getter is rechecked after an awaited capture and again directly
/// before a durable write, so it can be asked while anything may have changed.
/// A recheck that throws is not evidence of a live connection: it is answered as
/// a lost one, so no terminal outcome is recorded from it.
bool firmwareActivationLeaseIsLive(FirmwareActivationCaptureLease lease) {
  try {
    return lease.isLive;
  } on Object {
    return false;
  }
}

/// How the readback was placed after the transfer of the reconciled operation.
enum FirmwareActivationEvidenceFreshness {
  /// The app process that took the readback started after the transfer of the
  /// reconciled operation was reported complete.
  afterRestart('after_restart'),

  /// The transport session the readback was taken from connected after the
  /// transfer of the reconciled operation was reported complete.
  afterReconnect('after_reconnect');

  const FirmwareActivationEvidenceFreshness(this.code);

  final String code;
}

/// Normalized readback of the firmware one machine reports as running.
///
/// Every optional field is absent evidence, never a default: this library never
/// fills a build, a revision or a dirty flag in. Values are already normalized by
/// the adapter that read them, and a value that is not a usable identity (an
/// actually empty model, the app's unknown-serial marker, a revision shorter than
/// [firmwareActivationMinRevisionLength]) is passed as null rather than as
/// something that could be compared. Only a value that is actually unreported is
/// absent: reported identities are otherwise kept byte for byte, so a differently
/// padded value stays a different identity instead of being trimmed into a
/// matching one.
final class FirmwareActivationReadback {
  FirmwareActivationReadback({
    this.family,
    String? model,
    String? durableMachineId,
    int? installedBuild,
    String? installedSourceCommit,
    this.installedSourceDirty,
    required this.observation,
  }) : model = _requireReported(
         model,
         'model',
         _maxModelLength,
         absentMarker: _unknownModelMarker,
       ),
       durableMachineId = _requireReported(
         durableMachineId,
         'durableMachineId',
         _maxDurableMachineIdLength,
         absentMarker: _unknownDurableIdentity,
       ),
       installedSourceCommit = _requireRevision(
         installedSourceCommit,
         'installedSourceCommit',
       ),
       installedBuild = _requireBuild(installedBuild);

  /// Reported machine family, or null when the machine reported none.
  final FirmwareReleaseFamily? family;

  /// Reported model exactly as reported, or null when it is unreported, empty
  /// or only the app's unknown marker.
  final String? model;

  /// Durable identity the machine itself reports, exactly as reported, or null
  /// when it reported none or only the app's unknown-serial marker.
  final String? durableMachineId;

  /// Reported numeric build, or null when it is absent or not a build: an
  /// unreported build, or a reported zero, is missing evidence rather than
  /// another build.
  final int? installedBuild;

  /// Reported source revision, lowercased hex, or null when absent.
  final String? installedSourceCommit;

  /// Whether the reported build came from a dirty tree, or null when the machine
  /// reported nothing about it.
  final bool? installedSourceDirty;

  final FirmwareActivationObservation observation;
}

/// What a validated profile adapter states about activations of one candidate.
///
/// It is candidate-bound evidence the adapter derived from the pinned candidate
/// and its own family profile, and it carries that exact [pin] so it can only
/// ever describe the operation pinned to that same candidate: a build and a
/// source revision that coincide with another release are not enough. The source
/// part either states the trusted revision and dirty state or says that this
/// profile cannot supply them.
final class FirmwareActivationExpectation {
  FirmwareActivationExpectation({required this.pin, required this.source});

  /// The exact pinned candidate this expectation was derived from.
  final FirmwareActivationPin pin;

  final FirmwareActivationSourceExpectation source;
}

/// The source identity expectations of one candidate.
sealed class FirmwareActivationSourceExpectation {
  const FirmwareActivationSourceExpectation();
}

/// A trusted source revision and dirty state this profile can verify.
final class FirmwareActivationSupportedSourceExpectation
    extends FirmwareActivationSourceExpectation {
  FirmwareActivationSupportedSourceExpectation({
    required String revision,
    required this.dirty,
  }) : revision = _requireRevision(revision, 'revision')!;

  /// The built image declares a revision the pinned candidate cannot supply.
  final String revision;

  /// Whether that image was built from a dirty tree.
  final bool dirty;
}

/// A profile that cannot state a trusted source identity for this candidate.
final class FirmwareActivationUnsupportedSourceExpectation
    extends FirmwareActivationSourceExpectation {
  FirmwareActivationUnsupportedSourceExpectation(String reason)
    : reason = _requireReason(reason);

  final String reason;
}

/// Why supplied evidence was not enough to verify or refute an activation.
enum FirmwareActivationUnavailableReason {
  /// The recorded operation has no durable machine identity to match.
  unboundTarget('unbound_target'),

  /// The readback carried no machine family.
  anonymousFamily('anonymous_family'),

  /// The readback carried no known model.
  anonymousModel('anonymous_model'),

  /// The readback carried no durable machine identity.
  anonymousMachine('anonymous_machine'),

  /// The readback cannot be placed after the transfer of this operation.
  staleReadback('stale_readback'),

  /// The durable record does not carry the time at which its transfer was
  /// reported complete, so no supplied evidence can be placed after it.
  unknownStageTime('unknown_stage_time'),

  /// The profile adapter states no trusted source identity for this candidate.
  unsupportedSourceExpectation('unsupported_source_expectation'),

  /// The pinned candidate declares no source revision at all.
  missingPinnedSource('missing_pinned_source'),

  /// The readback carried no installed build.
  missingBuild('missing_build'),

  /// The readback carried no source revision.
  missingSource('missing_source'),

  /// The readback carried a source revision shorter than the prefix the profile
  /// evidences for this candidate.
  insufficientSourceEvidence('insufficient_source_evidence'),

  /// The readback carried no dirty state.
  missingDirty('missing_dirty'),

  /// The durable record is no longer the exact staged record the caller
  /// admitted, so no evidence is evaluated against it.
  stagedRecordChanged('store_changed'),

  /// The connection the readback was taken from is no longer the same live
  /// session, so nothing is recorded from it.
  captureLost('capture_lost');

  const FirmwareActivationUnavailableReason(this.code);

  final String code;
}

/// Why supplied evidence positively disagrees with the pinned candidate.
enum FirmwareActivationMismatchReason {
  /// The expectation was derived from another pinned candidate than the one
  /// this operation records.
  expectationPinMismatch('expectation_pin_mismatch'),

  /// The expectation states another source revision than the pinned candidate.
  expectationSourceMismatch('expectation_source_mismatch'),

  /// The readback reports another machine family.
  familyMismatch('family_mismatch'),

  /// The readback reports another known model.
  modelMismatch('model_mismatch'),

  /// The readback reports another durable machine identity.
  durableIdMismatch('durable_id_mismatch'),

  /// The readback reports another installed build.
  buildMismatch('build_mismatch'),

  /// The readback reports a source revision that is not the expected one.
  sourceMismatch('source_mismatch'),

  /// The readback reports a dirty state the expectation does not state.
  dirtyMismatch('dirty_mismatch');

  const FirmwareActivationMismatchReason(this.code);

  final String code;
}

/// Outcome of reconciling one operation against one supplied readback.
sealed class FirmwareActivationReconciliation {
  const FirmwareActivationReconciliation();
}

/// No durable evidence is recorded for the requested operation.
final class FirmwareActivationReconciliationUnknownOperation
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationUnknownOperation(
    this.operationId,
    this.detail,
  );

  final String operationId;
  final String detail;
}

/// The durable evidence exists but cannot be interpreted.
final class FirmwareActivationReconciliationUnreadable
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationUnreadable(this.problem, this.detail);

  final FirmwareActivationSnapshotProblem problem;
  final String detail;
}

/// The operation is recorded as a transfer intent only, so its transfer outcome
/// is unknown and it can never be verified from a readback.
final class FirmwareActivationReconciliationNotStaged
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationNotStaged(this.record);

  final FirmwareActivationRecord record;
}

/// The operation already holds terminal evidence from an earlier verification.
///
/// It says that a matching readback was observed once, not that the machine runs
/// that firmware now, and this call did not re-verify the machine.
final class FirmwareActivationReconciliationResolved
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationResolved(this.record);

  final FirmwareActivationRecord record;
}

/// The supplied evidence is missing, inconsistent or unsupported, so nothing is
/// claimed either way and the durable record is unchanged.
final class FirmwareActivationReconciliationUnavailable
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationUnavailable(this.reason, this.detail);

  final FirmwareActivationUnavailableReason reason;
  final String detail;
}

/// The supplied evidence positively disagrees with the pinned candidate. Nothing
/// is verified and the durable record is unchanged.
final class FirmwareActivationReconciliationMismatch
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationMismatch(
    this.reason,
    this.detail,
    this.record,
  );

  final FirmwareActivationMismatchReason reason;
  final String detail;
  final FirmwareActivationRecord record;
}

/// The readback matched, but the terminal outcome could not be recorded. The
/// previous evidence is intact for a refused write; an indeterminate write leaves
/// the durable outcome unknown, so a caller must re-read the record.
final class FirmwareActivationReconciliationNotPersisted
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationNotPersisted(
    this.rejection,
    this.detail,
  );

  final FirmwareActivationWriteRejection rejection;
  final String detail;
}

/// The exact staged operation matched fresh evidence and its terminal outcome is
/// durable.
final class FirmwareActivationReconciliationVerified
    extends FirmwareActivationReconciliation {
  const FirmwareActivationReconciliationVerified(this.record, this.freshness);

  /// The terminal durable record, identical to the staged one apart from its
  /// state.
  final FirmwareActivationRecord record;
  final FirmwareActivationEvidenceFreshness freshness;
}

/// Reconciles one durable staged operation against supplied fresh evidence.
///
/// It reads and writes only the injected [FirmwareActivationStore], dispatches
/// nothing, and owns no state between calls: two calls with the same evidence and
/// an unchanged record produce the same answer.
final class FirmwareActivationReconciler {
  const FirmwareActivationReconciler({required FirmwareActivationStore store})
    : _store = store;

  static const FirmwareActivationReconciliationUnavailable
  _missingPinnedSource = FirmwareActivationReconciliationUnavailable(
    FirmwareActivationUnavailableReason.missingPinnedSource,
    'the pinned candidate declares no source revision, so no source identity '
    'can be verified for it',
  );

  final FirmwareActivationStore _store;

  /// Reconciles [operationId] against [readback] and [expectation].
  ///
  /// A matching readback records the operation's terminal outcome. Every other
  /// answer leaves the durable evidence as it was found, except an indeterminate
  /// terminal write, whose outcome is reported as unknown instead of assumed.
  ///
  /// When [admitted] is given, only the exact staged record a caller admitted is
  /// reconciled: a record that state, stage time, target or pinned candidate
  /// changed after that admission is reported unavailable and never promoted.
  /// When [lease] is given, it is rechecked directly before the terminal write
  /// and a lost connection refuses that write, as does a recheck that throws.
  FirmwareActivationReconciliation reconcile({
    required String operationId,
    required FirmwareActivationExpectation expectation,
    required FirmwareActivationReadback readback,
    FirmwareActivationRecord? admitted,
    FirmwareActivationCaptureLease? lease,
  }) {
    final FirmwareActivationLookup lookup;
    try {
      lookup = _store.readForOperation(operationId);
    } on FormatException catch (error) {
      return FirmwareActivationReconciliationUnknownOperation(
        operationId,
        'the requested operation id is not a recorded identifier: '
        '${error.message}',
      );
    }
    switch (lookup) {
      case FirmwareActivationMissing():
        return FirmwareActivationReconciliationUnknownOperation(
          operationId,
          'no activation evidence is recorded for this operation',
        );
      case FirmwareActivationUnreadable(:final problem, :final detail):
        return FirmwareActivationReconciliationUnreadable(problem, detail);
      case FirmwareActivationFound(:final record):
        if (admitted != null && !_isSameStagedRecord(record, admitted)) {
          return const FirmwareActivationReconciliationUnavailable(
            FirmwareActivationUnavailableReason.stagedRecordChanged,
            'the durable record of this operation is no longer the staged '
            'record that was admitted, so no evidence is evaluated for it',
          );
        }
        return _reconcileRecord(record, expectation, readback, lease);
    }
  }

  FirmwareActivationReconciliation _reconcileRecord(
    FirmwareActivationRecord record,
    FirmwareActivationExpectation expectation,
    FirmwareActivationReadback readback,
    FirmwareActivationCaptureLease? lease,
  ) {
    final pin = record.pin;
    switch (record.state) {
      case FirmwareActivationState.transferIntent:
        return FirmwareActivationReconciliationNotStaged(record);
      case FirmwareActivationState.verifiedActive:
        return FirmwareActivationReconciliationResolved(record);
      case FirmwareActivationState.staged:
        break;
    }

    final stagedAt = record.stagedAt;
    if (stagedAt == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.unknownStageTime,
        'the durable record does not carry the time at which its transfer was '
        'reported complete, so supplied evidence cannot be placed after the '
        'transfer',
      );
    }

    final FirmwareActivationSupportedSourceExpectation sourceExpectation;
    switch (expectation.source) {
      case FirmwareActivationSupportedSourceExpectation supported:
        sourceExpectation = supported;
      case FirmwareActivationUnsupportedSourceExpectation unsupported:
        return FirmwareActivationReconciliationUnavailable(
          FirmwareActivationUnavailableReason.unsupportedSourceExpectation,
          unsupported.reason,
        );
    }
    final pinnedSource = pin.sourceCommit;
    if (pinnedSource == null) return _missingPinnedSource;

    final expectationProblem = _checkExpectation(
      record,
      expectation,
      sourceExpectation,
      pinnedSource,
    );
    if (expectationProblem != null) return expectationProblem;

    final freshness = _freshnessOf(stagedAt, readback.observation);
    if (freshness == null) {
      return FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.staleReadback,
        'the readback cannot be placed after the transfer of this operation: '
        'neither the process (${readback.observation.processStartedAt.toIso8601String()}) '
        'nor its connection '
        '(${readback.observation.sessionConnectedAt.toIso8601String()}) is '
        'in a later millisecond than the reported transfer '
        '(${stagedAt.toIso8601String()})',
      );
    }

    final identityProblem = _checkIdentity(record, readback);
    if (identityProblem != null) return identityProblem;

    final readbackProblem = _checkReadback(
      record,
      readback,
      sourceExpectation,
      pinnedSource,
    );
    if (readbackProblem != null) return readbackProblem;

    if (lease != null && !firmwareActivationLeaseIsLive(lease)) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.captureLost,
        'the connection this readback was taken from is no longer the same live '
        'session, so no terminal outcome is recorded from it',
      );
    }

    final terminal = record.asVerifiedActive();
    try {
      _store.recordVerifiedActive(
        operationId: record.operationId,
        target: record.target,
        pin: pin,
        expectedStagedAt: stagedAt,
      );
    } on FirmwareActivationWriteException catch (error) {
      if (error.rejection ==
          FirmwareActivationWriteRejection.stagedTimeMismatch) {
        return const FirmwareActivationReconciliationUnavailable(
          FirmwareActivationUnavailableReason.stagedRecordChanged,
          'the durable record of this operation was staged at another time than '
          'the record this evidence was evaluated against, so no terminal '
          'outcome is recorded from it',
        );
      }
      return FirmwareActivationReconciliationNotPersisted(
        error.rejection,
        error.message,
      );
    }
    return FirmwareActivationReconciliationVerified(terminal, freshness);
  }

  /// Checks the adapter's expectation against the immutable pin before any
  /// machine evidence is evaluated. A disagreement here is the adapter describing
  /// another candidate, so nothing about the machine is claimed.
  FirmwareActivationReconciliation? _checkExpectation(
    FirmwareActivationRecord record,
    FirmwareActivationExpectation expectation,
    FirmwareActivationSupportedSourceExpectation source,
    String pinnedSource,
  ) {
    if (!_samePin(expectation.pin, record.pin)) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.expectationPinMismatch,
        'the expectation was derived from another pinned candidate than the '
        'one this operation records (recorded release '
        '"${record.pin.releaseTag}", build ${record.pin.expectedBuild})',
        record,
      );
    }
    if (!pinnedSource.startsWith(source.revision)) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.expectationSourceMismatch,
        'the expectation states source "${source.revision}" but the '
        'operation is pinned to source "$pinnedSource"',
        record,
      );
    }
    return null;
  }

  FirmwareActivationEvidenceFreshness? _freshnessOf(
    DateTime stagedAt,
    FirmwareActivationObservation observation,
  ) {
    final stagedAtMillis = stagedAt.millisecondsSinceEpoch;
    if (observation.processStartedAt.millisecondsSinceEpoch > stagedAtMillis) {
      return FirmwareActivationEvidenceFreshness.afterRestart;
    }
    if (observation.sessionConnectedAt.millisecondsSinceEpoch >
        stagedAtMillis) {
      return FirmwareActivationEvidenceFreshness.afterReconnect;
    }
    return null;
  }

  FirmwareActivationReconciliation? _checkIdentity(
    FirmwareActivationRecord record,
    FirmwareActivationReadback readback,
  ) {
    final target = record.target;
    if (!target.hasDurableIdentity) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.unboundTarget,
        'the recorded operation has no durable machine identity, so no machine '
        'can be matched to it across a restart',
      );
    }
    final family = readback.family;
    if (family == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.anonymousFamily,
        'the readback reports no machine family',
      );
    }
    if (family != record.pin.family) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.familyMismatch,
        'the readback reports family "${family.wireName}" but the operation is '
        'pinned to family "${record.pin.family.wireName}"',
        record,
      );
    }
    final model = readback.model;
    if (model == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.anonymousModel,
        'the readback reports no known machine model',
      );
    }
    if (model != target.model) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.modelMismatch,
        'the readback reports model "${_bounded(model)}" but the operation is '
        'recorded for model "${_bounded(target.model)}"',
        record,
      );
    }
    final durableMachineId = readback.durableMachineId;
    if (durableMachineId == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.anonymousMachine,
        'the readback reports no durable machine identity',
      );
    }
    if (durableMachineId != target.durableMachineId) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.durableIdMismatch,
        'the readback reports another durable machine identity than the '
        'operation is recorded for',
        record,
      );
    }
    return null;
  }

  FirmwareActivationReconciliation? _checkReadback(
    FirmwareActivationRecord record,
    FirmwareActivationReadback readback,
    FirmwareActivationSupportedSourceExpectation source,
    String pinnedSource,
  ) {
    final pin = record.pin;
    final build = readback.installedBuild;
    if (build == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.missingBuild,
        'the readback reports no installed build, so it cannot show this '
        'candidate',
      );
    }
    if (build != pin.expectedBuild) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.buildMismatch,
        'the readback reports build $build but the pinned candidate states '
        'build ${pin.expectedBuild}',
        record,
      );
    }
    final revision = readback.installedSourceCommit;
    if (revision == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.missingSource,
        'the readback reports no source revision, so a matching build number '
        'cannot show which source the machine is running',
      );
    }
    if (revision.length < source.revision.length) {
      return FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.insufficientSourceEvidence,
        'the readback reports ${revision.length} characters of source revision '
        'but the expected source is evidenced by ${source.revision.length}, so '
        'the shorter observation cannot show this candidate',
      );
    }
    if (!_consistentWithPinnedSource(revision, source.revision, pinnedSource)) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.sourceMismatch,
        'the readback reports source "$revision" but the expected source is '
        '"${source.revision}" and the pinned source is "$pinnedSource"',
        record,
      );
    }
    final dirty = readback.installedSourceDirty;
    if (dirty == null) {
      return const FirmwareActivationReconciliationUnavailable(
        FirmwareActivationUnavailableReason.missingDirty,
        'the readback reports no source dirty state, so it cannot show that '
        'this candidate was built from the declared source',
      );
    }
    if (dirty != source.dirty) {
      return FirmwareActivationReconciliationMismatch(
        FirmwareActivationMismatchReason.dirtyMismatch,
        'the readback reports a ${dirty ? 'dirty' : 'clean'} source but the '
        'expected source is ${source.dirty ? 'dirty' : 'clean'}',
        record,
      );
    }
    return null;
  }
}

/// Whether two already-normalized pins describe the same candidate.
///
/// The comparison is over the whole persisted pin, so two releases that share a
/// build number and a source revision are still different candidates.
bool _samePin(FirmwareActivationPin left, FirmwareActivationPin right) =>
    jsonEncode(left.toJson()) == jsonEncode(right.toJson());

/// Whether [actual] is still exactly the staged record [admitted] describes:
/// the same operation, state, reported transfer millisecond, target and pinned
/// candidate.
bool _isSameStagedRecord(
  FirmwareActivationRecord actual,
  FirmwareActivationRecord admitted,
) =>
    actual.operationId == admitted.operationId &&
    actual.state == admitted.state &&
    actual.stagedAtMillis == admitted.stagedAtMillis &&
    _samePin(actual.pin, admitted.pin) &&
    jsonEncode(actual.target.toJson()) == jsonEncode(admitted.target.toJson());

/// Whether an already-normalized [observed] revision is consistent with both the
/// prefix [evidenced] a validated profile states and the full [pinned] source
/// revision of the persisted operation.
///
/// The observation must carry at least the evidenced characters and must agree
/// with the pinned source everywhere it extends, so a shorter observation and a
/// longer revision that only happens to share the evidenced prefix both fail.
bool _consistentWithPinnedSource(
  String observed,
  String evidenced,
  String pinned,
) => observed.startsWith(evidenced) && pinned.startsWith(observed);

/// A validated but caller-supplied value rendered for a diagnostic, clipped so a
/// lookalike value cannot flood a log line.
String _bounded(String value) =>
    value.length <= 40 ? value : '${value.substring(0, 40)}...';

String _requireSessionId(String sessionId) {
  final value = sessionId.trim();
  if (value.isEmpty) {
    throw ArgumentError.value(sessionId, 'sessionId', 'must be non-empty');
  }
  if (value.length > _maxSessionIdLength) {
    throw ArgumentError.value(
      sessionId,
      'sessionId',
      'must be at most $_maxSessionIdLength characters',
    );
  }
  _requirePrintable(value, 'sessionId');
  return value;
}

int _requireGeneration(int connectionGeneration) {
  if (connectionGeneration < 0) {
    throw ArgumentError.value(
      connectionGeneration,
      'connectionGeneration',
      'must not be negative',
    );
  }
  return connectionGeneration;
}

DateTime _requireTime(DateTime value, String name) {
  final utc = value.toUtc();
  if (utc.millisecondsSinceEpoch <= 0) {
    throw ArgumentError.value(value, name, 'must be after the Unix epoch');
  }
  return utc;
}

int? _requireBuild(int? installedBuild) {
  if (installedBuild == null || installedBuild == 0) return null;
  if (installedBuild < 0) {
    throw ArgumentError.value(
      installedBuild,
      'installedBuild',
      'must not be negative',
    );
  }
  return installedBuild;
}

/// A reported identity value exactly as the machine reported it.
///
/// Only an actually empty value or the app's unknown marker is absent evidence.
/// Nothing is trimmed off the value that is compared, so an identity that differs
/// from a recorded one only by edge whitespace or a control character stays a
/// different, unusable value instead of being trimmed into a match. The original
/// bytes are validated and then preserved.
String? _requireReported(
  String? value,
  String name,
  int maxLength, {
  required String absentMarker,
}) {
  if (value == null) return null;
  _requirePrintable(value, name);
  if (value.length > maxLength) {
    throw ArgumentError('$name must be at most $maxLength characters');
  }
  final unreported = value.trim();
  if (unreported.isEmpty || unreported == absentMarker) return null;
  return value;
}

/// A reported or expected source revision as comparable lowercase hex.
String? _requireRevision(String? value, String name) {
  if (value == null) return null;
  final revision = value.trim().toLowerCase();
  if (revision.isEmpty) return null;
  if (!_revisionPattern.hasMatch(revision)) {
    throw ArgumentError.value(
      value,
      name,
      'must be a normalized source revision of '
      '$firmwareActivationMinRevisionLength to '
      '$firmwareActivationMaxRevisionLength hex characters',
    );
  }
  return revision;
}

String _requireReason(String reason) {
  final value = reason.trim();
  if (value.isEmpty) {
    throw ArgumentError.value(reason, 'reason', 'must be non-empty');
  }
  if (value.length > _maxReasonLength) {
    throw ArgumentError.value(
      reason,
      'reason',
      'must be at most $_maxReasonLength characters',
    );
  }
  _requirePrintable(value, 'reason');
  return value;
}

void _requirePrintable(String value, String name) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) {
      throw ArgumentError('$name must not carry control characters');
    }
  }
}
