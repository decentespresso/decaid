/// Request admission, durable status and one bounded fresh-evidence check for a
/// recorded firmware activation.
///
/// The store, the profile expectation, the machine readback and the admission
/// decision are all injected. No caller-identifying authority, readback protocol
/// or power-cycle provenance is defined here: freshness stays an ordering claim
/// about supplied timestamps.
library;

import 'dart:convert';

import 'package:reaprime/src/services/firmware/firmware_activation_reconciler.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';

/// Which activation operation one request asks this app to perform.
enum FirmwareActivationAction {
  /// Read the durable record of exactly one operation, and nothing else.
  status,

  /// Reconcile exactly one staged operation against one fresh readback.
  reconcile,
}

/// The validated facts of exactly one activation request.
///
/// Both actions carry only the operation id after the single path decode, and
/// neither carries a machine, a candidate, a readback, a timestamp or a
/// permission: an activation request has no client evidence to submit.
final class FirmwareActivationRequest {
  const FirmwareActivationRequest.status(this.operationId)
    : action = FirmwareActivationAction.status;

  const FirmwareActivationRequest.reconcile(this.operationId)
    : action = FirmwareActivationAction.reconcile;

  final FirmwareActivationAction action;

  /// The operation id this request named, after the single path decode.
  final String operationId;
}

/// One admission decision about exactly one activation request.
enum FirmwareActivationAdmission {
  /// This exact request may read or reconcile this exact operation.
  admitted,

  /// This request may not act. It is the only non-authorizing answer.
  denied,
}

/// Injected request authority for one activation status read or reconciliation.
///
/// There is no default implementation and no fallback scope: without one the
/// routes answer `operation_unconfigured`, and an authority that denies or
/// throws is never an admission. [C] is the server-owned request context, so an
/// authority can verify the caller its own composition already trusts instead
/// of a submitted field, and two requests with identical bodies stay
/// distinguishable.
abstract interface class FirmwareActivationAuthority<C> {
  FirmwareActivationAdmission admit(
    FirmwareActivationRequest request,
    C context,
  );
}

/// Stable codes this library reports itself.
abstract final class FirmwareActivationRefusal {
  /// No activation capability is installed, so nothing was observed or touched.
  static const String unconfigured = 'operation_unconfigured';

  /// The injected authority did not admit exactly this request.
  static const String notAuthorized = 'not_authorized';

  /// Another reconciliation of this coordinator is still in flight, so this
  /// request read no evidence and changed nothing.
  static const String reconcileInProgress = 'reconcile_in_progress';

  /// The injected profile source stated no expectation for the pinned
  /// candidate, so no machine was read.
  static const String expectationUnavailable = 'expectation_unavailable';

  /// No fresh readback was available for the pinned candidate, so nothing was
  /// claimed either way.
  static const String readbackUnavailable = 'readback_unavailable';

  /// The durable record holding this operation changed to another target or
  /// candidate while the readback was captured, so no verification is claimed
  /// for the record this request admitted.
  static const String storeChanged = 'store_changed';

  /// The connection the readback was taken from was no longer the same live
  /// session, so nothing was recorded from that readback.
  static const String captureLost = 'capture_lost';
}

/// What one durable activation record can be reported as.
enum FirmwareActivationStatus {
  /// No record is held for the named operation.
  unknownOperation('unknown_operation'),

  /// The record exists but cannot be interpreted.
  unreadable('unreadable'),

  /// The transfer intent is recorded and its outcome is unknown.
  transferIndeterminate('transfer_indeterminate'),

  /// The transfer is recorded as complete and still awaits a fresh readback.
  staged('staged'),

  /// A fresh matching readback was observed once. It is not a claim about what
  /// the machine is running now.
  verifiedPreviously('verified_previously'),

  /// No activation capability is installed, or this request is not admitted.
  unavailable('unavailable');

  const FirmwareActivationStatus(this.wireName);

  final String wireName;
}

/// Outcome of one durable activation status read.
final class FirmwareActivationStatusResult {
  const FirmwareActivationStatusResult._({
    required this.operationId,
    required this.status,
    this.reason,
  });

  const FirmwareActivationStatusResult.unknownOperation(String operationId)
    : this._(
        operationId: operationId,
        status: FirmwareActivationStatus.unknownOperation,
      );

  const FirmwareActivationStatusResult.unreadable(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationStatus.unreadable,
        reason: reason,
      );

  const FirmwareActivationStatusResult.transferIndeterminate(String operationId)
    : this._(
        operationId: operationId,
        status: FirmwareActivationStatus.transferIndeterminate,
      );

  const FirmwareActivationStatusResult.staged(String operationId)
    : this._(operationId: operationId, status: FirmwareActivationStatus.staged);

  const FirmwareActivationStatusResult.verifiedPreviously(String operationId)
    : this._(
        operationId: operationId,
        status: FirmwareActivationStatus.verifiedPreviously,
      );

  const FirmwareActivationStatusResult.unavailable(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationStatus.unavailable,
        reason: reason,
      );

  final String operationId;

  final FirmwareActivationStatus status;

  /// Stable snake_case code, or null when the status alone answers.
  final String? reason;
}

/// Outcome of one reconciliation request.
enum FirmwareActivationReconcileStatus {
  /// This request observed a fresh matching readback and its terminal outcome is
  /// durable. It is the only outcome that describes a verification made now.
  verifiedActive('verified_active'),

  /// The operation already held terminal evidence from an earlier readback. This
  /// request read no evidence and made no claim about the machine now.
  verifiedPreviously('verified_previously'),

  /// The recorded transfer intent's outcome is unknown, so no evidence was read
  /// and nothing was promoted.
  transferIndeterminate('transfer_indeterminate'),

  /// The supplied evidence positively disagrees with the pinned candidate.
  mismatch('mismatch'),

  /// The readback matched but the terminal outcome is not durable.
  notPersisted('not_persisted'),

  /// The evidence was missing, stale, unsupported or replaced, so nothing is
  /// claimed either way.
  inconclusive('inconclusive'),

  /// No record is held for the named operation.
  unknownOperation('unknown_operation'),

  /// The record exists but cannot be interpreted.
  unreadable('unreadable'),

  /// This request was not admitted or could not be attempted.
  refused('refused'),

  /// No activation capability is installed.
  unavailable('unavailable');

  const FirmwareActivationReconcileStatus(this.wireName);

  final String wireName;
}

/// Outcome of one reconciliation request, in sanitized terms only.
///
/// It carries no record, store path, pin, digest, machine identity, session,
/// connection generation or raw diagnostic: [reason] is always one of this
/// app's stable codes, and [freshness] is only set for a verification made by
/// this request.
final class FirmwareActivationReconcileResult {
  const FirmwareActivationReconcileResult._({
    required this.operationId,
    required this.status,
    this.reason,
    this.freshness,
  });

  const FirmwareActivationReconcileResult.verifiedActive(
    String operationId,
    FirmwareActivationEvidenceFreshness freshness,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.verifiedActive,
        freshness: freshness,
      );

  const FirmwareActivationReconcileResult._unspecified(
    String operationId,
    FirmwareActivationReconcileStatus status,
  ) : this._(operationId: operationId, status: status);

  const FirmwareActivationReconcileResult.verifiedPreviously(String operationId)
    : this._unspecified(
        operationId,
        FirmwareActivationReconcileStatus.verifiedPreviously,
      );

  const FirmwareActivationReconcileResult.transferIndeterminate(
    String operationId,
  ) : this._unspecified(
        operationId,
        FirmwareActivationReconcileStatus.transferIndeterminate,
      );

  const FirmwareActivationReconcileResult.unknownOperation(String operationId)
    : this._unspecified(
        operationId,
        FirmwareActivationReconcileStatus.unknownOperation,
      );

  const FirmwareActivationReconcileResult.refused(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.refused,
        reason: reason,
      );

  const FirmwareActivationReconcileResult.unavailable(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.unavailable,
        reason: reason,
      );

  const FirmwareActivationReconcileResult.mismatch(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.mismatch,
        reason: reason,
      );

  const FirmwareActivationReconcileResult.notPersisted(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.notPersisted,
        reason: reason,
      );

  const FirmwareActivationReconcileResult.inconclusive(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.inconclusive,
        reason: reason,
      );

  const FirmwareActivationReconcileResult.unreadable(
    String operationId,
    String reason,
  ) : this._(
        operationId: operationId,
        status: FirmwareActivationReconcileStatus.unreadable,
        reason: reason,
      );

  final String operationId;

  final FirmwareActivationReconcileStatus status;

  /// Stable snake_case code, or null when the status alone answers.
  final String? reason;

  /// How this request's own verification was placed after the transfer, or null
  /// for every outcome that is not a verification made now.
  final FirmwareActivationEvidenceFreshness? freshness;
}

/// One fresh readback together with the trusted recheck of the connection it was
/// taken from.
///
/// The lease is produced by the same capture as the readback, so it can only
/// describe the session that readback was observed on, and it is never derived
/// from a request.
final class FirmwareActivationCapturedReadback {
  const FirmwareActivationCapturedReadback({
    required this.readback,
    required this.lease,
  });

  final FirmwareActivationReadback readback;
  final FirmwareActivationCaptureLease lease;
}

/// The injected, already-normalized evidence one reconciliation may use.
///
/// A host installs one only for a machine family whose profile it has validated.
/// Both answers are bound to the exact persisted [FirmwareActivationPin], so a
/// source cannot describe another candidate, and neither is derived from the
/// submitted request.
abstract interface class FirmwareActivationEvidenceSource {
  /// The trusted expectation this profile can state for [pin], or null when it
  /// can state none. A profile that cannot verify the source identity answers
  /// with [FirmwareActivationUnsupportedSourceExpectation] instead.
  FirmwareActivationExpectation? expectationFor(FirmwareActivationPin pin);

  /// One fresh readback of the machine this app is connected to, or null when no
  /// readback is available. It is asked for exactly [pin] and only after the
  /// durable record was found staged. The lease it returns rechecks the same
  /// session and connection generation the readback was taken from.
  Future<FirmwareActivationCapturedReadback?> capture({
    required FirmwareActivationPin pin,
  });
}

/// Reads durable activation status and runs at most one fresh-evidence check.
///
/// It owns the one [FirmwareActivationStore] it reads and reconciles, keeps no
/// evidence between calls, and never restarts, retries, replays or dispatches
/// anything.
final class FirmwareActivationCoordinator<C> {
  FirmwareActivationCoordinator({
    required FirmwareActivationStore store,
    required this._evidence,
    required this._authority,
  }) : _store = store,
       _reconciler = FirmwareActivationReconciler(store: store);

  final FirmwareActivationStore _store;
  final FirmwareActivationEvidenceSource _evidence;
  final FirmwareActivationAuthority<C> _authority;
  final FirmwareActivationReconciler _reconciler;

  bool _reconciling = false;

  /// Reports the durable record of exactly [operationId].
  ///
  /// It reads nothing but that record: no machine, source, preview, upload or
  /// fresh readback, and it writes nothing, so a status after an app restart is
  /// the record on disk.
  FirmwareActivationStatusResult status({
    required String operationId,
    required C context,
  }) {
    if (!_admit(FirmwareActivationRequest.status(operationId), context)) {
      return FirmwareActivationStatusResult.unavailable(
        operationId,
        FirmwareActivationRefusal.notAuthorized,
      );
    }
    return _statusOf(operationId);
  }

  /// Reconciles exactly [operationId] against one injected readback.
  ///
  /// Nothing is read from a machine for a record that is not staged, for a pin
  /// this profile cannot describe, or while another reconciliation is in flight.
  /// The terminal outcome is only ever written by the reviewed reconciler, and
  /// only a verification it reported for the record this request admitted is
  /// reported as `verified_active`. A record substituted for that admitted
  /// staged record, or a connection lost before the terminal write, is answered
  /// as inconclusive with nothing written.
  Future<FirmwareActivationReconcileResult> reconcile({
    required String operationId,
    required C context,
  }) async {
    if (!_admit(FirmwareActivationRequest.reconcile(operationId), context)) {
      return FirmwareActivationReconcileResult.refused(
        operationId,
        FirmwareActivationRefusal.notAuthorized,
      );
    }

    final FirmwareActivationLookup lookup;
    try {
      lookup = _store.readForOperation(operationId);
    } on FormatException {
      return FirmwareActivationReconcileResult.unknownOperation(operationId);
    }
    final FirmwareActivationRecord admitted;
    switch (lookup) {
      case FirmwareActivationMissing():
        return FirmwareActivationReconcileResult.unknownOperation(operationId);
      case FirmwareActivationUnreadable(:final problem):
        return FirmwareActivationReconcileResult.unreadable(
          operationId,
          problem.code,
        );
      case FirmwareActivationFound(:final record):
        switch (record.state) {
          case FirmwareActivationState.transferIntent:
            return FirmwareActivationReconcileResult.transferIndeterminate(
              operationId,
            );
          case FirmwareActivationState.verifiedActive:
            return FirmwareActivationReconcileResult.verifiedPreviously(
              operationId,
            );
          case FirmwareActivationState.staged:
            admitted = record;
        }
    }

    if (_reconciling) {
      return FirmwareActivationReconcileResult.refused(
        operationId,
        FirmwareActivationRefusal.reconcileInProgress,
      );
    }
    _reconciling = true;
    try {
      final pin = admitted.pin;
      final FirmwareActivationExpectation? expectation;
      try {
        expectation = _evidence.expectationFor(pin);
      } on Object {
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          FirmwareActivationRefusal.expectationUnavailable,
        );
      }
      if (expectation == null) {
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          FirmwareActivationRefusal.expectationUnavailable,
        );
      }
      if (!_samePin(expectation.pin, pin)) {
        return FirmwareActivationReconcileResult.mismatch(
          operationId,
          FirmwareActivationMismatchReason.expectationPinMismatch.code,
        );
      }
      if (expectation.source
          is FirmwareActivationUnsupportedSourceExpectation) {
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          FirmwareActivationUnavailableReason.unsupportedSourceExpectation.code,
        );
      }

      final FirmwareActivationCapturedReadback? captured;
      try {
        captured = await _evidence.capture(pin: pin);
      } on Object {
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          FirmwareActivationRefusal.readbackUnavailable,
        );
      }
      if (captured == null) {
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          FirmwareActivationRefusal.readbackUnavailable,
        );
      }
      if (!firmwareActivationLeaseIsLive(captured.lease)) {
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          FirmwareActivationRefusal.captureLost,
        );
      }

      return _project(
        operationId,
        admitted,
        _reconciler.reconcile(
          operationId: operationId,
          expectation: expectation,
          readback: captured.readback,
          admitted: admitted,
          lease: captured.lease,
        ),
      );
    } finally {
      _reconciling = false;
    }
  }

  /// Projects one reconciler answer onto sanitized terms, and only reports a
  /// verification for the record this request admitted.
  FirmwareActivationReconcileResult _project(
    String operationId,
    FirmwareActivationRecord admitted,
    FirmwareActivationReconciliation reconciliation,
  ) {
    switch (reconciliation) {
      case FirmwareActivationReconciliationUnknownOperation():
        return FirmwareActivationReconcileResult.unknownOperation(operationId);
      case FirmwareActivationReconciliationUnreadable(:final problem):
        return FirmwareActivationReconcileResult.unreadable(
          operationId,
          problem.code,
        );
      case FirmwareActivationReconciliationNotStaged():
        return FirmwareActivationReconcileResult.transferIndeterminate(
          operationId,
        );
      case FirmwareActivationReconciliationResolved():
        return FirmwareActivationReconcileResult.verifiedPreviously(
          operationId,
        );
      case FirmwareActivationReconciliationUnavailable(:final reason):
        return FirmwareActivationReconcileResult.inconclusive(
          operationId,
          reason.code,
        );
      case FirmwareActivationReconciliationMismatch(:final reason):
        return FirmwareActivationReconcileResult.mismatch(
          operationId,
          reason.code,
        );
      case FirmwareActivationReconciliationNotPersisted(:final rejection):
        return FirmwareActivationReconcileResult.notPersisted(
          operationId,
          rejection.code,
        );
      case FirmwareActivationReconciliationVerified(
        :final record,
        :final freshness,
      ):
        if (!_sameRecordIdentity(record, admitted)) {
          return FirmwareActivationReconcileResult.inconclusive(
            operationId,
            FirmwareActivationRefusal.storeChanged,
          );
        }
        if (!_stillTerminal(operationId, admitted)) {
          return FirmwareActivationReconcileResult.inconclusive(
            operationId,
            FirmwareActivationRefusal.storeChanged,
          );
        }
        return FirmwareActivationReconcileResult.verifiedActive(
          operationId,
          freshness,
        );
    }
  }

  FirmwareActivationStatusResult _statusOf(String operationId) {
    final FirmwareActivationLookup lookup;
    try {
      lookup = _store.readForOperation(operationId);
    } on FormatException {
      return FirmwareActivationStatusResult.unknownOperation(operationId);
    }
    switch (lookup) {
      case FirmwareActivationMissing():
        return FirmwareActivationStatusResult.unknownOperation(operationId);
      case FirmwareActivationUnreadable(:final problem):
        return FirmwareActivationStatusResult.unreadable(
          operationId,
          problem.code,
        );
      case FirmwareActivationFound(:final record):
        return switch (record.state) {
          FirmwareActivationState.transferIntent =>
            FirmwareActivationStatusResult.transferIndeterminate(operationId),
          FirmwareActivationState.staged =>
            FirmwareActivationStatusResult.staged(operationId),
          FirmwareActivationState.verifiedActive =>
            FirmwareActivationStatusResult.verifiedPreviously(operationId),
        };
    }
  }

  /// Whether the durable record still holds this operation's terminal evidence.
  bool _stillTerminal(String operationId, FirmwareActivationRecord admitted) {
    final FirmwareActivationLookup lookup;
    try {
      lookup = _store.readForOperation(operationId);
    } on FormatException {
      return false;
    }
    return switch (lookup) {
      FirmwareActivationFound(:final record) =>
        record.state == FirmwareActivationState.verifiedActive &&
            _sameRecordIdentity(record, admitted),
      _ => false,
    };
  }

  bool _admit(FirmwareActivationRequest request, C context) {
    final FirmwareActivationAdmission decision;
    try {
      decision = _authority.admit(request, context);
    } on Object {
      return false;
    }
    return decision == FirmwareActivationAdmission.admitted;
  }
}

/// Whether two records describe the same operation, target, staged time and
/// pinned candidate.
bool _sameRecordIdentity(
  FirmwareActivationRecord left,
  FirmwareActivationRecord right,
) =>
    left.operationId == right.operationId &&
    left.stagedAtMillis == right.stagedAtMillis &&
    _samePin(left.pin, right.pin) &&
    jsonEncode(left.target.toJson()) == jsonEncode(right.target.toJson());

/// Whether two already-normalized pins describe the same candidate.
bool _samePin(FirmwareActivationPin left, FirmwareActivationPin right) =>
    jsonEncode(left.toJson()) == jsonEncode(right.toJson());
