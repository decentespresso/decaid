/// Injected request admission and operation-scoped cancellation for one
/// prepared online firmware install.
///
/// Scope of this slice: no production authority, no authentication model, no
/// UI, no schedule and no device, transport or protocol work. Both collaborators
/// are injected, so every claim below is demonstrated against fakes; a
/// composition that installs neither authority nor coordinator answers
/// `operation_unconfigured` and mints, dispatches and erases nothing.
///
/// What this library establishes:
///
/// * Every confirmation and every cancellation needs its own admission decision
///   for exactly the request that was submitted, including the action, the
///   operation id and, for a confirmation, the resubmitted candidate identity,
///   the explicit user affirmation and the submitted warning codes. The
///   decision is also given the server-side context of that request, so two
///   requests with identical bodies are still distinguishable and a caller's
///   submitted JSON is never the whole story. Nothing else is authority: not the
///   preview id, not the candidate echo, not the warning acknowledgement, not a
///   loopback origin and not an existing firmware route. Only
///   [FirmwareOnlineAdmission.admitted] authorizes anything; a missing
///   authority, a denial and a throwing authority are all non-authorizing.
/// * One admitted confirmation owns the one cancellation signal of that
///   operation. The signal is created before the confirmation is delegated and
///   is never created, replaced or re-targeted by a refused, duplicate, stale,
///   ended or unauthorized request, so a cancellation can only reach the exact
///   confirmation this library admitted. It is a signal of its own and never the
///   ambient HTTP request, the legacy firmware cancel route, a raw or bundled
///   upload, or another operation's dispatch.
/// * A matching cancellation requests a stop. It never proves that nothing was
///   erased, that the transfer ended, that the machine is unchanged or that a
///   fresh readback happened; only the delegated apply's own evidence classifies
///   the terminal state, and a stop request after the pre-erase guard approved
///   stays indeterminate. A repeated request for the same in-flight operation is
///   acknowledged as a request again rather than reported as a completed stop.
///
/// What this library deliberately does not establish:
///
/// * No trusted caller identity, account, scope, token or signature is defined
///   here. [FirmwareOnlineOperationAuthority] is external evidence supplied by a
///   host that already knows how to trust its callers, and it reads that
///   evidence from the request context the host hands it; this library invents
///   no permission and reuses no existing scope.
/// * No apply, verification, staging, activation, readback or replay. It calls
///   the existing single-use confirmation and never re-prepares, retries or
///   re-dispatches, and a lost HTTP response is not retried into a success.
library;

import 'dart:async';

import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';

/// What one request asks the host to do to exactly one prepared operation.
enum FirmwareOnlineOperationAction { confirm, cancel }

/// The validated facts of exactly one request, as the injected authority sees
/// them.
///
/// Every field is the validated value the route accepted: the operation id after
/// the single path decode, and for a confirmation the candidate identity,
/// explicit affirmation and warning codes the caller resubmitted. A cancellation
/// carries no candidate, affirmation or warning codes, because it has none.
/// These facts are the caller's submission only; the request's own server-side
/// context is passed to [FirmwareOnlineOperationAuthority.admit] beside them.
final class FirmwareOnlineOperationRequest {
  FirmwareOnlineOperationRequest._({
    required this.action,
    required this.operationId,
    this.candidate,
    this.userConfirmed,
    List<String>? warningCodes,
  }) : warningCodes = warningCodes == null
           ? null
           : List<String>.unmodifiable(warningCodes);

  factory FirmwareOnlineOperationRequest.confirm({
    required String operationId,
    required FirmwareOnlineCandidateIdentity candidate,
    required bool userConfirmed,
    required List<String> warningCodes,
  }) => FirmwareOnlineOperationRequest._(
    action: FirmwareOnlineOperationAction.confirm,
    operationId: operationId,
    candidate: candidate,
    userConfirmed: userConfirmed,
    warningCodes: warningCodes,
  );

  factory FirmwareOnlineOperationRequest.cancel({
    required String operationId,
  }) => FirmwareOnlineOperationRequest._(
    action: FirmwareOnlineOperationAction.cancel,
    operationId: operationId,
  );

  final FirmwareOnlineOperationAction action;

  /// The operation id this request named, after the single path decode.
  final String operationId;

  /// The candidate identity a confirmation resubmitted, or null for a cancel.
  final FirmwareOnlineCandidateIdentity? candidate;

  /// Whether a confirmation recorded an explicit user affirmation, or null for
  /// a cancel.
  final bool? userConfirmed;

  /// The warning codes a confirmation resubmitted, or null for a cancel.
  final List<String>? warningCodes;
}

/// One admission decision about exactly one request.
enum FirmwareOnlineAdmission {
  /// This exact request may act on this exact operation.
  admitted,

  /// This request may not act. It is the only non-authorizing answer.
  denied,
}

/// Injected request authority for one online confirmation or cancellation.
///
/// A host installs one only when it can answer for the exact request it is
/// given, using whatever trusted caller identity its own composition already
/// has. There is no default implementation and no fallback scope: without one
/// both routes answer `operation_unconfigured`. A throwing [admit] is treated
/// exactly like [FirmwareOnlineAdmission.denied], never as an admission and
/// never as a server fault, and it must answer before anything is minted.
///
/// [context] is server-owned, not caller-supplied: the web boundary passes the
/// concrete request object it received, so an authority can verify headers or
/// read its own request context instead of trusting a body field. [C] keeps this
/// library independent of the web framework; the same authority is never asked
/// twice about one request and one decision is never reused for another.
abstract interface class FirmwareOnlineOperationAuthority<C> {
  FirmwareOnlineAdmission admit(
    FirmwareOnlineOperationRequest request,
    C context,
  );
}

/// Refusal codes this library reports itself.
abstract final class FirmwareOnlineOperationRefusal {
  /// No operation capability is installed, so nothing was observed or touched.
  static const String unconfigured = 'operation_unconfigured';

  /// The injected authority did not admit exactly this request.
  static const String notAuthorized = 'not_authorized';

  /// No confirmation of the named operation is in flight here, so there is
  /// nothing this request could stop.
  static const String cancelNotInFlight = 'cancel_not_in_flight';
}

enum FirmwareOnlineCancelStatus {
  /// A stop was requested for exactly the in-flight confirmation of the named
  /// operation. It is a request and nothing more: it never proves that no erase
  /// happened, that anything ended or that the machine is unchanged.
  requested,

  /// Refused: no stop was requested and no other operation's signal was touched.
  refused,

  /// No operation capability is installed, so nothing was observed or touched.
  unavailable,
}

/// Outcome of one [FirmwareOnlineOperationCoordinator.cancel] call.
final class FirmwareOnlineCancelResult {
  const FirmwareOnlineCancelResult._({
    required this.status,
    required this.operationId,
    this.reason,
  });

  const FirmwareOnlineCancelResult.requested(String operationId)
    : this._(
        status: FirmwareOnlineCancelStatus.requested,
        operationId: operationId,
      );

  const FirmwareOnlineCancelResult.refused(String operationId, String reason)
    : this._(
        status: FirmwareOnlineCancelStatus.refused,
        operationId: operationId,
        reason: reason,
      );

  const FirmwareOnlineCancelResult.unavailable(
    String operationId,
    String reason,
  ) : this._(
        status: FirmwareOnlineCancelStatus.unavailable,
        operationId: operationId,
        reason: reason,
      );

  final FirmwareOnlineCancelStatus status;

  /// The operation id this request named, echoed unchanged.
  final String operationId;

  /// Stable snake_case code, or null when a stop was requested.
  final String? reason;
}

/// Admits one confirmation or cancellation and owns the stop signal of the one
/// confirmation it admitted.
///
/// Every call supplies the server-side context of the request it admits, and
/// only the injected authority decides; this class never supplies a default
/// context or a positive default decision. It keeps no durable state, writes and
/// dispatches nothing itself, and never re-prepares, retries or replays. The
/// confirmation itself is the existing single-use one on the injected
/// [FirmwareOnlinePreviewService].
final class FirmwareOnlineOperationCoordinator<C> {
  FirmwareOnlineOperationCoordinator({
    required this._previews,
    required this._authority,
  });

  final FirmwareOnlinePreviewService _previews;
  final FirmwareOnlineOperationAuthority<C> _authority;

  _AdmittedConfirmation? _admitted;

  /// The one preview owner this coordinator confirms and cancels.
  ///
  /// A host that composes previews and confirmations uses this instance for
  /// both, so a prepared preview and its confirmation can never belong to
  /// different owners.
  FirmwareOnlinePreviewService get previews => _previews;

  /// Admits exactly one confirmation of [confirmation] and forwards it as the
  /// cancellation owner of that operation.
  ///
  /// The admission decision and the one-signal claim are made before the
  /// delegated confirmation is awaited, so a second, duplicate or competing
  /// request is refused here without creating, replacing or re-targeting the
  /// signal of the confirmation that is already in flight.
  Future<FirmwareOnlineConfirmResult> confirm({
    required FirmwareOnlineConfirmation confirmation,
    required C context,
  }) async {
    final operationId = confirmation.operationId;
    final refusal = _admit(
      FirmwareOnlineOperationRequest.confirm(
        operationId: operationId,
        candidate: confirmation.candidate,
        userConfirmed: confirmation.userConfirmed,
        warningCodes: confirmation.warningCodes,
      ),
      context,
    );
    if (refusal != null) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: refusal,
      );
    }
    if (_admitted != null) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.confirmInProgress,
      );
    }

    final admitted = _AdmittedConfirmation(operationId);
    _admitted = admitted;
    try {
      return await _previews.confirm(
        confirmation: confirmation,
        cancellation: admitted.cancellation,
      );
    } finally {
      if (identical(_admitted, admitted)) _admitted = null;
    }
  }

  /// Requests a stop for exactly the in-flight confirmation of [operationId].
  ///
  /// It admits the request first, so an unauthorized, unknown, stale, ended or
  /// unrelated cancellation neither requests a stop nor affects anything else.
  /// When it does match, it only completes that operation's own signal, once.
  FirmwareOnlineCancelResult cancel({
    required String operationId,
    required C context,
  }) {
    final refusal = _admit(
      FirmwareOnlineOperationRequest.cancel(operationId: operationId),
      context,
    );
    if (refusal != null) {
      return FirmwareOnlineCancelResult.refused(operationId, refusal);
    }
    final admitted = _admitted;
    if (admitted == null || admitted.operationId != operationId) {
      return FirmwareOnlineCancelResult.refused(
        operationId,
        FirmwareOnlineOperationRefusal.cancelNotInFlight,
      );
    }
    admitted.requestStop();
    return FirmwareOnlineCancelResult.requested(operationId);
  }

  String? _admit(FirmwareOnlineOperationRequest request, C context) {
    final FirmwareOnlineAdmission decision;
    try {
      decision = _authority.admit(request, context);
    } on Object {
      return FirmwareOnlineOperationRefusal.notAuthorized;
    }
    return decision == FirmwareOnlineAdmission.admitted
        ? null
        : FirmwareOnlineOperationRefusal.notAuthorized;
  }
}

/// The one stop signal of one accepted confirmation.
final class _AdmittedConfirmation {
  _AdmittedConfirmation(this.operationId);

  final String operationId;
  final Completer<void> _stop = Completer<void>();

  /// The only signal handed to this confirmation, and to nothing else.
  Future<void> get cancellation => _stop.future;

  /// Requests a stop once. A repeat of the same request is an acknowledgement
  /// and changes nothing, so it cannot report a second, stronger claim.
  void requestStop() {
    if (_stop.isCompleted) return;
    _stop.complete();
  }
}
