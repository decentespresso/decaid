/// Managed apply eligibility, one-use proposal acknowledgement and dark
/// fake-device orchestration for one pinned firmware candidate.
///
/// Scope of this slice: no REST route, no UI, no schedule, no production caller,
/// no device, transport or protocol work. The session reader, the package
/// acquirer, the compatibility evaluator and the uploader are injected, so every
/// claim below is demonstrated against fakes and synthetic packages, not against
/// a real DE1 or Bengle.
///
/// What the service establishes:
///
/// * A proposal only exists for a machine whose family and model are known, whose
///   family matches the candidate, whose model the candidate declares, and whose
///   injected compatibility outcome is [FirmwareManagedCompatibility.compatible].
///   A known incompatibility, an unsupported target, an unidentified machine or
///   an unverified package is refused before an acknowledgement can exist, so no
///   confirmation can override it.
/// * The package is acquired and fully verified (length, digest, archive
///   structure, manifest, image digest and family header) before an uploader is
///   ever invoked, and the verified package has to be pinned to the very
///   candidate that was requested. A candidate whose own release version or
///   prerelease flag disagrees with its descriptor tag and channel is refused
///   before anything is acquired, and a package the acquirer verified against
///   another release, another release version or prerelease flag, asset
///   identity or content pin is refused.
/// * The proposal pins the exact candidate (release tag and version, release and
///   asset identities, descriptor and archive digests, expected build, source
///   commit) together with the observed session identity, connection generation,
///   target machine, installed build and source readback, and evaluated warning
///   and compatibility facts.
/// * Applying requires a service-minted, single-use acknowledgement for exactly
///   that proposal; it is not a boolean, not persisted and carries no permission.
///   The acknowledgement is claimed before the first await, a new
///   acknowledgement or a discard is refused while a confirmed apply is in
///   flight, and an apply whose refreshed session, generation, machine identity,
///   installed readback, compatibility outcome or warning facts differ from what
///   was acknowledged is refused. [FirmwareManagedApplyService.discard]
///   abandons the current proposal without writing or dispatching.
/// * Identity is re-read immediately before the intent is persisted and the
///   dispatch is armed, and the uploader receives a synchronous pre-erase guard.
///   The adapter contract is: call the guard with the session identity the
///   transport is currently bound to, do not await between an approving guard and
///   the erase, and do not erase when the guard throws. The guard approves one
///   erase per operation and refuses after the operation has finished.
/// * The exact intent is persisted before the uploader is called, and a staged
///   record is written only after the uploader reports verified transfer success.
///   A refused intent write, a refused staged write, a pre-erase failure and an
///   indeterminate transfer are reported as what they are; nothing is staged,
///   nothing is retried and nothing is replayed. Once the pre-erase guard has
///   approved, a cancellation, a reported pre-erase failure or a thrown adapter
///   fault is reported as indeterminate with the intent preserved, never as not
///   started and never as staged. Faults of the injected reader, acquirer and
///   uploader are reported as typed results instead of being re-thrown.
/// * A transfer that finished without an approving guard is a proven no-start
///   outcome, so its own durable transfer intent is released after the adapter
///   has reported and no later dispatch from that operation can occur. Only that
///   exact intent is deleted, and a refused or indeterminate release is reported
///   instead of being reported as cleanup. An attempt whose guard approved keeps
///   its intent, because the machine may already have been erased.
/// * A machine whose only recorded evidence is a terminal verified activation may
///   start a new operation: that historical record is carried on the proposal so
///   it is never mistaken for a claim about the firmware running now, and the
///   store supersedes it when the new intent is recorded. A transfer intent or a
///   staged record still refuses a new proposal, across a restart too, because
///   its outcome is unknown or its machine may already have been erased.
///
/// What this slice deliberately does not establish:
///
/// * The pre-erase guard is the whole validation-to-dispatch guarantee this slice
///   can offer. An adapter that awaits between an approving guard and its erase
///   cannot be detected here, and no real family readback, image-header format or
///   compatibility rule is claimed. [FirmwareManagedSessionReader] and
///   [FirmwareManagedCompatibilityEvaluator] are supplied with external evidence;
///   nothing in this library invents either.
/// * No operation is resumed or replayed on restart, and no clear/reset beyond the
///   exact no-start release above exists: staged and ambiguous evidence stays in
///   place until a separate reconciler verifies it.
/// * Transfer completion is never reported as activation: the legacy NDJSON `done`
///   meaning is untouched and no activation state is claimed here.
// ignore_for_file: prefer_initializing_formals
library;

import 'dart:math';

import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// Upper bound on the warning facts one proposal carries.
const int firmwareManagedMaxWarningCodes = 16;

const int _maxEvaluatorCodeLength = 64;

const int _maxEvaluatorCodesPerList = 8;

/// The identity value the rest of the app uses for an unreported machine serial.
const String _unknownDurableIdentity = '0';

final RegExp _evaluatorCodePattern = RegExp(r'^[a-z][a-z0-9_]*$');

/// Warning codes this service derives from observed evidence. Facts reported by
/// the injected [FirmwareManagedCompatibilityEvaluator] are additional codes.
abstract final class FirmwareManagedWarningCode {
  /// The installed build equals the candidate build: a reinstall, not an update.
  static const String reinstallSameBuild = 'reinstall_same_build';

  /// The candidate build is lower than the installed build.
  static const String downswitchLowerBuild = 'downswitch_lower_build';

  /// The machine did not report an installed build.
  static const String installedBuildUnknown = 'installed_build_unknown';

  /// The machine did not report installed source/readback evidence.
  static const String installedSourceReadbackUnknown =
      'installed_source_readback_unknown';

  /// The machine reported no durable identity, so this proposal is bound to the
  /// transport session and connection generation only.
  static const String durableIdentityUnknown = 'durable_identity_unknown';
}

/// Machine evidence one injected [FirmwareManagedSessionReader] observed.
///
/// Every optional field is exactly that: absent evidence, never a default. The
/// service derives a warning from an absent build or readback and refuses an
/// unidentified family or model; it never fills a value in.
final class FirmwareManagedMachineEvidence {
  FirmwareManagedMachineEvidence({
    this.family,
    this.model,
    this.durableMachineId,
    required String sessionId,
    required int connectionGeneration,
    this.installedBuild,
    this.installedSourceCommit,
    this.installedSourceDirty,
  }) : sessionId = _requireSessionId(sessionId),
       connectionGeneration = _requireGeneration(connectionGeneration);

  /// Reported machine family, or null when the machine did not identify one.
  final FirmwareReleaseFamily? family;

  /// Reported machine model, or null when the machine did not identify one.
  final String? model;

  /// Durable identity the machine itself reports, when one is available. A
  /// shared transport name is not an identity and must not be passed here.
  final String? durableMachineId;

  /// Identity of the transport session this evidence was read from.
  final String sessionId;

  /// Connection generation of that session, incremented by its owner on every
  /// reconnect.
  final int connectionGeneration;

  /// Installed numeric build, or null when not read back.
  final int? installedBuild;

  /// Installed source revision as read back (full or prefix), or null.
  final String? installedSourceCommit;

  /// Whether the installed readback reported a dirty source tree, or null.
  final bool? installedSourceDirty;

  /// The reported model, or null when it is absent or the app's unknown marker.
  String? get knownModel {
    final reported = model?.trim();
    if (reported == null || reported.isEmpty || reported == 'Unknown') {
      return null;
    }
    return reported;
  }
}

/// Machine identity the adapter observes at the moment it is about to erase.
final class FirmwareManagedEraseBoundary {
  const FirmwareManagedEraseBoundary({
    required this.sessionId,
    required this.connectionGeneration,
    required this.durableMachineId,
  });

  final String sessionId;
  final int connectionGeneration;
  final String? durableMachineId;
}

/// Why a synchronous pre-erase guard refused.
enum FirmwareManagedPreEraseRejection {
  sessionMismatch('session_mismatch'),
  alreadyApproved('already_approved'),
  cancelled('cancelled'),
  notArmed('not_armed');

  const FirmwareManagedPreEraseRejection(this.code);

  final String code;
}

/// Refusal the adapter must honour by not erasing.
final class FirmwareManagedPreEraseRejected implements Exception {
  const FirmwareManagedPreEraseRejected(this.reason, this.message);

  final FirmwareManagedPreEraseRejection reason;
  final String message;

  @override
  String toString() =>
      'FirmwareManagedPreEraseRejected(${reason.code}): $message';
}

/// Synchronous check an uploader calls immediately before its first machine
/// write. It must be called with the identity the transport is bound to at that
/// moment and without an await between its return and the erase.
typedef FirmwareManagedPreEraseGuard = void Function(
  FirmwareManagedEraseBoundary boundary,
);

/// What an uploader reports about one transfer.
enum FirmwareManagedTransferStatus {
  succeeded,
  failedBeforeErase,
  cancelled,
  failedAfterErase,
  indeterminate,
}

/// The uploader's own account of the transfer. Only [succeeded] is treated as
/// verified transfer completion, and only for an operation whose pre-erase guard
/// approved.
final class FirmwareManagedTransferOutcome {
  const FirmwareManagedTransferOutcome._(this.status, this.detail);

  const FirmwareManagedTransferOutcome.succeeded()
    : this._(FirmwareManagedTransferStatus.succeeded, null);

  const FirmwareManagedTransferOutcome.failedBeforeErase([String? detail])
    : this._(FirmwareManagedTransferStatus.failedBeforeErase, detail);

  const FirmwareManagedTransferOutcome.cancelled([String? detail])
    : this._(FirmwareManagedTransferStatus.cancelled, detail);

  const FirmwareManagedTransferOutcome.failedAfterErase([String? detail])
    : this._(FirmwareManagedTransferStatus.failedAfterErase, detail);

  const FirmwareManagedTransferOutcome.indeterminate([String? detail])
    : this._(FirmwareManagedTransferStatus.indeterminate, detail);

  final FirmwareManagedTransferStatus status;
  final String? detail;
}

/// Dispatch seam. The real DE1 uploader is wired in a later slice; this slice
/// only defines what a conforming adapter must do.
abstract interface class FirmwareManagedUploader {
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  });
}

/// What an injected compatibility evaluator concluded about one candidate on one
/// machine.
enum FirmwareManagedCompatibility {
  compatible,
  incompatible,
  unsupportedTarget,
}

/// The evaluator's conclusion plus the facts it based it on.
final class FirmwareManagedCompatibilityAssessment {
  const FirmwareManagedCompatibilityAssessment({
    required this.outcome,
    this.reasonCodes = const [],
    this.unknownCodes = const [],
  });

  final FirmwareManagedCompatibility outcome;

  /// Evidenced restriction codes. Reported, never bypassed by a confirmation.
  final List<String> reasonCodes;

  /// Compatibility/history facts the evaluator could not establish. Each becomes
  /// a warning code the acknowledgement has to cover.
  final List<String> unknownCodes;
}

/// Injected compatibility decision.
///
/// No rule ships from this library: which combinations are known incompatible,
/// unsupported, or unknown is external evidence, and the evaluator is the only
/// place that decides it.
abstract interface class FirmwareManagedCompatibilityEvaluator {
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  });
}

/// Injected fresh machine evidence source.
abstract interface class FirmwareManagedSessionReader {
  Future<FirmwareManagedMachineEvidence> read();
}

/// Injected package acquisition seam. [FirmwarePackageAcquirer] implements it.
abstract interface class FirmwareManagedPackageAcquirer {
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  });
}

/// One eligible, verified, un-acknowledged proposal.
///
/// Nothing here is durable and nothing here authorizes a write: it exists so a
/// caller can show the exact candidate, machine and warning facts, and it is
/// invalid as soon as its session, machine, warnings or compatibility change.
final class FirmwareManagedProposal {
  FirmwareManagedProposal._({
    required this.operationId,
    required this.package,
    required this.pin,
    required this.target,
    required this.sessionId,
    required this.connectionGeneration,
    required this.installedBuild,
    required this.installedSourceCommit,
    required this.installedSourceDirty,
    required List<String> warningCodes,
    required List<String> compatibilityReasonCodes,
    required List<String> compatibilityUnknownCodes,
    required this.priorTerminalActivation,
  }) : warningCodes = List<String>.unmodifiable(warningCodes),
       compatibilityReasonCodes = List<String>.unmodifiable(
         compatibilityReasonCodes,
       ),
       compatibilityUnknownCodes = List<String>.unmodifiable(
         compatibilityUnknownCodes,
       );

  /// Identity of this one operation. Never reused for a new proposal.
  final String operationId;

  /// The verified package, verified against [candidate] before this existed.
  final FirmwareVerifiedPackage package;

  /// Exact candidate pin recorded as transfer intent before a dispatch.
  final FirmwareActivationPin pin;

  /// The machine this proposal is for.
  final FirmwareActivationTarget target;

  final String sessionId;
  final int connectionGeneration;

  /// Installed numeric build the machine reported when this proposal was
  /// prepared, or null when it reported none.
  final int? installedBuild;

  /// Installed source revision as reported then, trimmed, or null when the
  /// machine reported none.
  final String? installedSourceCommit;

  /// Whether that readback reported a dirty source tree, or null when it
  /// reported nothing.
  final bool? installedSourceDirty;

  /// Every warning fact an acknowledgement has to cover, sorted, without
  /// duplicates.
  final List<String> warningCodes;

  /// Evidenced restriction codes reported by the evaluator (display only).
  final List<String> compatibilityReasonCodes;

  /// Unknown compatibility facts reported by the evaluator.
  final List<String> compatibilityUnknownCodes;

  /// The terminal evidence this machine already held, when it held one.
  ///
  /// It records that a matching readback verified an earlier operation once. It
  /// is not evidence of the firmware the machine runs now, it authorizes
  /// nothing, and the store supersedes it when this operation's intent is
  /// recorded.
  final FirmwareActivationRecord? priorTerminalActivation;

  FirmwareReleaseCandidate get candidate => package.candidate;

  String get releaseTag => pin.releaseTag;

  FirmwareReleaseFamily get family => pin.family;

  FirmwareReleaseChannel get channel => pin.channel;

  int get expectedBuild => pin.expectedBuild;
}

/// A service-minted acknowledgement of one proposal's exact facts.
///
/// It is single-use: a later acknowledgement of the same proposal supersedes it,
/// and it is consumed when an apply is admitted. It carries no permission beyond
/// that proposal and cannot be reconstructed by a caller.
final class FirmwareManagedAcknowledgement {
  FirmwareManagedAcknowledgement._({
    required this.operationId,
    required this.pinKey,
    required this.family,
    required this.model,
    required this.durableMachineId,
    required this.sessionId,
    required this.connectionGeneration,
    required List<String> warningCodes,
  }) : warningCodes = List<String>.unmodifiable(warningCodes);

  final String operationId;
  final String pinKey;
  final FirmwareReleaseFamily family;
  final String model;
  final String? durableMachineId;
  final String sessionId;
  final int connectionGeneration;
  final List<String> warningCodes;

  bool _used = false;
}

enum FirmwareManagedProposalStatus { ready, rejected, cancelled }

enum FirmwareManagedProposalRejection {
  operationInProgress('operation_in_progress'),
  machineNotIdentified('machine_not_identified'),
  wrongMachineFamily('wrong_machine_family'),
  modelNotSupported('model_not_supported'),
  knownIncompatible('known_incompatible'),
  unsupportedTarget('unsupported_target'),
  invalidCompatibilityAssessment('invalid_compatibility_assessment'),
  pendingOperationExists('pending_operation_exists'),
  durableStateUnreadable('durable_state_unreadable'),
  candidateNotPinned('candidate_not_pinned'),
  packageNotVerified('package_not_verified'),
  packageCandidateMismatch('package_candidate_mismatch'),
  sessionReadFailed('session_read_failed'),
  packageAcquisitionFailed('package_acquisition_failed'),
  cancelled('cancelled');

  const FirmwareManagedProposalRejection(this.code);

  final String code;
}

/// Outcome of one [FirmwareManagedApplyService.prepare] call.
final class FirmwareManagedProposalResult {
  const FirmwareManagedProposalResult._({
    required this.status,
    this.proposal,
    this.rejection,
    this.detail,
  });

  const FirmwareManagedProposalResult.ready(FirmwareManagedProposal proposal)
    : this._(status: FirmwareManagedProposalStatus.ready, proposal: proposal);

  const FirmwareManagedProposalResult.cancelled()
    : this._(status: FirmwareManagedProposalStatus.cancelled);

  factory FirmwareManagedProposalResult.rejected(
    FirmwareManagedProposalRejection rejection,
    String detail,
  ) => FirmwareManagedProposalResult._(
    status: FirmwareManagedProposalStatus.rejected,
    rejection: rejection,
    detail: detail.length <= _maxDetailLength
        ? detail
        : '${detail.substring(0, _maxDetailLength)}...',
  );

  final FirmwareManagedProposalStatus status;
  final FirmwareManagedProposal? proposal;
  final FirmwareManagedProposalRejection? rejection;
  final String? detail;

  bool get isReady => status == FirmwareManagedProposalStatus.ready;
}

/// What the durable record and the uploader establish about one apply attempt.
enum FirmwareManagedApplyStatus {
  /// Refused before any durable write and before any dispatch.
  rejected,

  /// Intent is recorded and the uploader reported, or threw, a failure before
  /// the pre-erase guard approved, so no write happened, but the durable intent
  /// remains.
  notStarted,

  /// Intent is recorded and the transfer outcome is unknown, was cancelled or
  /// failed after the erase, or failed at all once the guard had approved.
  indeterminate,

  /// The uploader reported verified transfer success but the staged record could
  /// not be written. Nothing is staged.
  stagedWriteRejected,

  /// Intent and staged records are both durable.
  staged,
}

enum FirmwareManagedApplyRejection {
  applyInFlight('apply_in_flight'),
  proposalNotCurrent('proposal_not_current'),
  acknowledgementRequired('acknowledgement_required'),
  acknowledgementNotCurrent('acknowledgement_not_current'),
  acknowledgementUsed('acknowledgement_used'),
  sessionChanged('session_changed'),
  connectionGenerationChanged('connection_generation_changed'),
  machineChanged('machine_changed'),
  warningsChanged('warnings_changed'),
  sessionReadFailed('session_read_failed'),
  knownIncompatible('known_incompatible'),
  unsupportedTarget('unsupported_target'),
  invalidCompatibilityAssessment('invalid_compatibility_assessment'),
  pendingOperationExists('pending_operation_exists'),
  durableStateUnreadable('durable_state_unreadable'),
  cancelled('cancelled'),
  intentWriteRejected('intent_write_rejected'),
  intentWriteIndeterminate('intent_write_indeterminate');

  const FirmwareManagedApplyRejection(this.code);

  final String code;
}

/// What happened to the durable transfer intent of an apply attempt.
enum FirmwareManagedIntentCleanup {
  /// The intent is still recorded: either nothing of this attempt was recorded,
  /// or its outcome was not a proven pre-erase outcome and its evidence is kept.
  retained,

  /// The exact pre-erase intent of this attempt was deleted, so it stays neither
  /// pending nor blocking for a later operation.
  released,

  /// Deleting the intent was refused, so the intent is still recorded.
  releaseFailed,

  /// The deletion outcome is unknown, so the durable record has to be re-read.
  releaseIndeterminate,
}

/// Outcome of one [FirmwareManagedApplyService.apply] call.
final class FirmwareManagedApplyResult {
  const FirmwareManagedApplyResult._({
    required this.status,
    this.rejection,
    this.detail,
    this.activation,
    this.intentCleanup = FirmwareManagedIntentCleanup.retained,
    this.cleanupRejection,
  });

  final FirmwareManagedApplyStatus status;
  final FirmwareManagedApplyRejection? rejection;
  final String? detail;

  /// The durable record this attempt left behind, when one exists.
  final FirmwareActivationRecord? activation;

  /// What happened to this attempt's own transfer intent.
  final FirmwareManagedIntentCleanup intentCleanup;

  /// Why a release was refused or could not be observed, when one was attempted.
  final FirmwareActivationWriteRejection? cleanupRejection;

  bool get isStaged => status == FirmwareManagedApplyStatus.staged;
}

const int _maxDetailLength = 200;

/// How a [FirmwareManagedApplyService] holds a proposal, as observed by
/// [FirmwareManagedApplyService.proposalState].
enum FirmwareManagedProposalState {
  /// The service holds exactly this proposal and accepts a discard of it.
  current,

  /// A confirmed apply of this proposal is in flight, so a discard is refused.
  applying,

  /// The service does not hold this proposal.
  absent,
}

/// The proposal ownership one caller outside this library needs, and no more.
///
/// Preparation, ownership, acknowledgement and apply are one seam on purpose:
/// [FirmwareManagedApplyService] is the only implementation, so a caller asks
/// the service that actually holds the proposal and dispatches it, instead of
/// keeping an ownership opinion of its own or applying on another instance.
abstract interface class FirmwareManagedProposalDelegate {
  /// Acquires and verifies [candidate] and builds one live proposal.
  Future<FirmwareManagedProposalResult> prepare({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  });

  /// Reports how this delegate holds [proposal] without changing it.
  FirmwareManagedProposalState proposalState(FirmwareManagedProposal proposal);

  /// Mints the current single-use acknowledgement for [proposal].
  FirmwareManagedAcknowledgement acknowledge(FirmwareManagedProposal proposal);

  /// Applies [proposal] with [acknowledgement] through the injected uploader.
  Future<FirmwareManagedApplyResult> apply({
    required FirmwareManagedProposal proposal,
    required FirmwareManagedAcknowledgement? acknowledgement,
    Future<void>? cancellation,
  });

  /// Abandons [proposal], or throws [StateError] when it must be kept.
  void discard(FirmwareManagedProposal proposal);
}

/// Dark managed apply orchestration for one firmware operation at a time.
///
/// It owns at most one live proposal, mints one current acknowledgement for it,
/// admits one apply at a time and clears both when the attempt finishes. It keeps
/// no other state, writes nothing but the injected [FirmwareActivationStore]
/// record, and never retries or resumes anything on its own.
final class FirmwareManagedApplyService
    implements FirmwareManagedProposalDelegate {
  FirmwareManagedApplyService({
    required FirmwareActivationStore activationStore,
    required FirmwareManagedSessionReader sessionReader,
    required FirmwareManagedPackageAcquirer packageAcquirer,
    required FirmwareManagedCompatibilityEvaluator compatibilityEvaluator,
    required FirmwareManagedUploader uploader,
    String Function()? operationIdFactory,
  }) : _activationStore = activationStore,
       _sessionReader = sessionReader,
       _packageAcquirer = packageAcquirer,
       _compatibilityEvaluator = compatibilityEvaluator,
       _uploader = uploader,
       _operationIdFactory = operationIdFactory;

  final FirmwareActivationStore _activationStore;
  final FirmwareManagedSessionReader _sessionReader;
  final FirmwareManagedPackageAcquirer _packageAcquirer;
  final FirmwareManagedCompatibilityEvaluator _compatibilityEvaluator;
  final FirmwareManagedUploader _uploader;
  final String Function()? _operationIdFactory;
  final Random _random = Random.secure();

  _ManagedOperation? _operation;
  bool _applyInFlight = false;

  /// Acquires and verifies [candidate], then builds the one live proposal for the
  /// machine the injected reader currently reports.
  ///
  /// Machine evidence is checked before the archive is downloaded, the archive is
  /// fully verified before the proposal exists, and the compatibility outcome is
  /// the injected evaluator's. Nothing is written and nothing is dispatched.
  @override
  Future<FirmwareManagedProposalResult> prepare({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    if (_operation != null) {
      return FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.operationInProgress,
        'another managed firmware proposal is already in progress',
      );
    }
    if (!_releaseMetadataMatchesDescriptor(candidate)) {
      return FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.candidateNotPinned,
        'the requested candidate release version or prerelease flag disagrees '
        'with its descriptor tag "${candidate.descriptor.tag.value}"',
      );
    }

    final artifact = candidate.descriptor.manifest.artifact;
    final flag = _CancellationFlag(cancellation);
    final operation = _ManagedOperation(_newOperationId());
    _operation = operation;
    var ready = false;
    try {
      final FirmwareManagedMachineEvidence machine;
      try {
        machine = await _sessionReader.read();
      } on Object catch (error) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.sessionReadFailed,
          'machine_evidence_read_failed: ${error.runtimeType}',
        );
      }
      if (flag.fired) return const FirmwareManagedProposalResult.cancelled();

      final ineligible = _requireEligibleMachine(machine, artifact);
      if (ineligible != null) return ineligible;

      final target = _targetFor(machine);
      final prior = _priorEvidence(target);
      if (prior.rejection != null) {
        return FirmwareManagedProposalResult.rejected(
          prior.rejection!,
          prior.detail!,
        );
      }

      final assessment = _assess(artifact, machine);
      if (assessment == null) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.invalidCompatibilityAssessment,
          'the injected compatibility evaluator returned a malformed assessment',
        );
      }
      final blocked = _blockedBy(assessment);
      if (blocked != null) return blocked;

      final warnings = _warnings(artifact, machine, assessment.unknownCodes);
      if (warnings == null) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.invalidCompatibilityAssessment,
          'the evaluated warning facts exceed $firmwareManagedMaxWarningCodes '
          'codes',
        );
      }

      final FirmwarePackageResult packageResult;
      try {
        packageResult = await _packageAcquirer.acquire(
          candidate: candidate,
          cancellation: cancellation,
        );
      } on Object catch (error) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.packageAcquisitionFailed,
          'package_acquisition_failed: ${error.runtimeType}',
        );
      }
      if (flag.fired) return const FirmwareManagedProposalResult.cancelled();
      if (!packageResult.isVerified) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.packageNotVerified,
          packageResult.rejection?.code ?? 'package_not_verified',
        );
      }
      final verified = packageResult.package!;

      final FirmwareActivationPin pin;
      final FirmwareActivationPin verifiedPin;
      try {
        pin = FirmwareActivationPin.fromCandidate(candidate);
        verifiedPin = FirmwareActivationPin.fromCandidate(verified.candidate);
      } on FormatException catch (error) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.candidateNotPinned,
          error.message,
        );
      }
      if (!_samePinnedCandidate(pin, verifiedPin, candidate, verified)) {
        return FirmwareManagedProposalResult.rejected(
          FirmwareManagedProposalRejection.packageCandidateMismatch,
          'the verified package is pinned to another candidate than '
          '"${candidate.releaseTag}"',
        );
      }

      final proposal = FirmwareManagedProposal._(
        operationId: operation.operationId,
        package: verified,
        pin: pin,
        target: target,
        sessionId: machine.sessionId,
        connectionGeneration: machine.connectionGeneration,
        installedBuild: machine.installedBuild,
        installedSourceCommit: _normalizedSourceCommit(
          machine.installedSourceCommit,
        ),
        installedSourceDirty: machine.installedSourceDirty,
        warningCodes: warnings,
        compatibilityReasonCodes: _validatedCodes(assessment.reasonCodes),
        compatibilityUnknownCodes: _validatedCodes(assessment.unknownCodes),
        priorTerminalActivation: prior.terminal,
      );
      operation.attach(proposal);
      ready = true;
      return FirmwareManagedProposalResult.ready(proposal);
    } finally {
      if (!ready && identical(_operation, operation)) _operation = null;
    }
  }

  /// Mints the current single-use acknowledgement for [proposal].
  ///
  /// A previous acknowledgement of the same proposal is superseded, so only the
  /// latest confirmation can dispatch, and minting is refused while a confirmed
  /// apply of that proposal is in flight.
  @override
  FirmwareManagedAcknowledgement acknowledge(FirmwareManagedProposal proposal) {
    if (_applyInFlight) {
      throw StateError(
        'a confirmed apply of this operation is already running',
      );
    }
    final operation = _operation;
    if (operation == null || !identical(operation.proposal, proposal)) {
      throw StateError('this proposal is no longer current');
    }
    if (operation.dispatching) {
      throw StateError('this operation has already been dispatched');
    }
    operation.acknowledgement?._used = true;
    final acknowledgement = FirmwareManagedAcknowledgement._(
      operationId: proposal.operationId,
      pinKey: _pinKey(proposal.pin),
      family: proposal.target.family,
      model: proposal.target.model,
      durableMachineId: proposal.target.durableMachineId,
      sessionId: proposal.sessionId,
      connectionGeneration: proposal.connectionGeneration,
      warningCodes: proposal.warningCodes,
    );
    operation.acknowledgement = acknowledgement;
    return acknowledgement;
  }

  /// Reports how this service holds [proposal] without changing it.
  ///
  /// Read-only: it observes the same operation [discard] acts on, so a caller
  /// can tell a proposal the service no longer holds from one it refuses to
  /// release, without discarding anything.
  @override
  FirmwareManagedProposalState proposalState(FirmwareManagedProposal proposal) {
    final operation = _operation;
    if (operation == null || !identical(operation.proposal, proposal)) {
      return FirmwareManagedProposalState.absent;
    }
    return _applyInFlight
        ? FirmwareManagedProposalState.applying
        : FirmwareManagedProposalState.current;
  }

  /// Abandons [proposal] without writing anything and without dispatching.
  ///
  /// The operation stops being current, so its acknowledgements are dead and a
  /// caller that no longer wants the candidate can prepare another proposal. It
  /// is refused while a confirmed apply of that proposal is in flight.
  @override
  void discard(FirmwareManagedProposal proposal) {
    if (_applyInFlight) {
      throw StateError(
        'a confirmed apply of this operation is already running',
      );
    }
    final operation = _operation;
    if (operation == null || !identical(operation.proposal, proposal)) {
      throw StateError('this proposal is no longer current');
    }
    operation.finish();
    _operation = null;
  }

  /// Applies [proposal] with [acknowledgement] through the injected uploader.
  ///
  /// The acknowledgement is claimed before the first await, so it cannot be
  /// superseded under this call while a caller still holds it. Machine identity
  /// is re-read after that claim and before the intent is persisted, so a change
  /// in session, generation, machine, installed readback, compatibility facts or
  /// warnings refuses the attempt with nothing written and nothing dispatched.
  /// The intent is persisted before the uploader is called and the staged record
  /// only after verified transfer success.
  @override
  Future<FirmwareManagedApplyResult> apply({
    required FirmwareManagedProposal proposal,
    required FirmwareManagedAcknowledgement? acknowledgement,
    Future<void>? cancellation,
  }) async {
    final operation = _operation;
    if (_applyInFlight) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.applyInFlight,
        'another managed firmware apply is already in progress',
      );
    }
    if (operation == null || !identical(operation.proposal, proposal)) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.proposalNotCurrent,
        'this proposal is no longer current',
      );
    }
    if (acknowledgement == null) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.acknowledgementRequired,
        'this candidate has not been acknowledged',
      );
    }
    if (acknowledgement.operationId != proposal.operationId) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.acknowledgementNotCurrent,
        'this acknowledgement belongs to another proposal',
      );
    }
    if (!identical(operation.acknowledgement, acknowledgement) ||
        acknowledgement._used) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.acknowledgementUsed,
        'this acknowledgement has already been used or superseded',
      );
    }

    _applyInFlight = true;
    acknowledgement._used = true;
    final flag = _CancellationFlag(cancellation);
    operation.cancellation = flag;
    try {
      final FirmwareManagedMachineEvidence machine;
      try {
        machine = await _sessionReader.read();
      } on Object catch (error) {
        return _rejectedApply(
          FirmwareManagedApplyRejection.sessionReadFailed,
          'machine_evidence_read_failed: ${error.runtimeType}',
        );
      }
      if (flag.fired) {
        return _rejectedApply(
          FirmwareManagedApplyRejection.cancelled,
          'the apply was cancelled before dispatch',
        );
      }
      final changed = _requireUnchanged(proposal, machine);
      if (changed != null) return changed;

      if (flag.fired) {
        return _rejectedApply(
          FirmwareManagedApplyRejection.cancelled,
          'the apply was cancelled before dispatch',
        );
      }
      final pending = _priorEvidence(proposal.target);
      if (pending.rejection != null) {
        return _rejectedApply(
          pending.rejection ==
                  FirmwareManagedProposalRejection.durableStateUnreadable
              ? FirmwareManagedApplyRejection.durableStateUnreadable
              : FirmwareManagedApplyRejection.pendingOperationExists,
          pending.detail ?? 'durable activation evidence is in the way',
        );
      }

      try {
        _activationStore.recordTransferIntent(
          operationId: proposal.operationId,
          target: proposal.target,
          pin: proposal.pin,
        );
      } on FirmwareActivationWriteException catch (error) {
        return _rejectedApply(
          error is FirmwareActivationIndeterminateWriteException
              ? FirmwareManagedApplyRejection.intentWriteIndeterminate
              : FirmwareManagedApplyRejection.intentWriteRejected,
          '${error.rejection.code}: ${error.message}',
        );
      }
      operation.intentRecorded = true;

      operation.arm();
      final FirmwareManagedTransferOutcome outcome;
      try {
        outcome = await _uploader.transfer(
          package: proposal.package,
          guard: _guardFor(operation),
          cancellation: cancellation,
        );
      } on Object catch (error) {
        operation.disarm();
        return _noStartOrIndeterminate(
          operation,
          'uploader_failed: ${error.runtimeType}',
        );
      }
      operation.disarm();
      return _resolve(operation, outcome);
    } finally {
      operation.finish();
      _applyInFlight = false;
      if (identical(_operation, operation)) _operation = null;
    }
  }

  FirmwareManagedApplyResult _resolve(
    _ManagedOperation operation,
    FirmwareManagedTransferOutcome outcome,
  ) {
    final proposal = operation.proposal!;
    switch (outcome.status) {
      case FirmwareManagedTransferStatus.succeeded:
        if (!operation.eraseApproved) {
          return FirmwareManagedApplyResult._(
            status: FirmwareManagedApplyStatus.indeterminate,
            detail:
                'the uploader reported success without a pre-erase approval',
            activation: _recorded(proposal.operationId),
          );
        }
        try {
          _activationStore.recordStaged(
            operationId: proposal.operationId,
            target: proposal.target,
            pin: proposal.pin,
          );
        } on FirmwareActivationWriteException catch (error) {
          return FirmwareManagedApplyResult._(
            status: FirmwareManagedApplyStatus.stagedWriteRejected,
            detail: '${error.rejection.code}: ${error.message}',
            activation: _recorded(proposal.operationId),
          );
        }
        return FirmwareManagedApplyResult._(
          status: FirmwareManagedApplyStatus.staged,
          detail: outcome.detail,
          activation: _recorded(proposal.operationId),
        );
      case FirmwareManagedTransferStatus.failedBeforeErase:
      case FirmwareManagedTransferStatus.cancelled:
        return _noStartOrIndeterminate(operation, outcome.detail);
      case FirmwareManagedTransferStatus.failedAfterErase:
      case FirmwareManagedTransferStatus.indeterminate:
        return FirmwareManagedApplyResult._(
          status: FirmwareManagedApplyStatus.indeterminate,
          detail: outcome.detail,
          activation: _recorded(proposal.operationId),
        );
    }
  }

  /// A stopped transfer is only no start while the pre-erase guard has not
  /// approved. Once it has, the machine may already have been erased, so the
  /// durable intent stays and the attempt is reported as indeterminate.
  ///
  /// A proven no-start attempt releases its own intent: the adapter has reported
  /// and the operation is disarmed, so no later dispatch can come from it, and
  /// the machine is untouched. The release is attempted and reported, never
  /// assumed.
  FirmwareManagedApplyResult _noStartOrIndeterminate(
    _ManagedOperation operation,
    String? detail,
  ) {
    final proposal = operation.proposal!;
    if (operation.eraseApproved) {
      return FirmwareManagedApplyResult._(
        status: FirmwareManagedApplyStatus.indeterminate,
        detail: detail,
        activation: _recorded(proposal.operationId),
      );
    }
    final cleanup = operation.intentRecorded
        ? _releaseIntent(proposal)
        : const _IntentRelease(FirmwareManagedIntentCleanup.retained, null);
    return FirmwareManagedApplyResult._(
      status: FirmwareManagedApplyStatus.notStarted,
      detail: detail,
      activation: _recorded(proposal.operationId),
      intentCleanup: cleanup.outcome,
      cleanupRejection: cleanup.rejection,
    );
  }

  _IntentRelease _releaseIntent(FirmwareManagedProposal proposal) {
    try {
      _activationStore.releaseTransferIntent(
        operationId: proposal.operationId,
        target: proposal.target,
        pin: proposal.pin,
      );
      return const _IntentRelease(FirmwareManagedIntentCleanup.released, null);
    } on FirmwareActivationIndeterminateWriteException catch (error) {
      return _IntentRelease(
        FirmwareManagedIntentCleanup.releaseIndeterminate,
        error.rejection,
      );
    } on FirmwareActivationWriteException catch (error) {
      return _IntentRelease(
        FirmwareManagedIntentCleanup.releaseFailed,
        error.rejection,
      );
    }
  }

  FirmwareActivationRecord? _recorded(String operationId) {
    final lookup = _activationStore.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record : null;
  }

  FirmwareManagedApplyResult _rejectedApply(
    FirmwareManagedApplyRejection rejection,
    String detail,
  ) => FirmwareManagedApplyResult._(
    status: FirmwareManagedApplyStatus.rejected,
    rejection: rejection,
    detail: detail.length <= _maxDetailLength
        ? detail
        : '${detail.substring(0, _maxDetailLength)}...',
  );

  FirmwareManagedPreEraseGuard _guardFor(_ManagedOperation operation) {
    return (FirmwareManagedEraseBoundary boundary) {
      if (operation.finished || !operation.dispatching) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.notArmed,
          'this managed operation is no longer armed',
        );
      }
      final cancellation = operation.cancellation;
      if (cancellation != null && cancellation.fired) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.cancelled,
          'this managed operation was cancelled',
        );
      }
      if (operation.eraseApproved) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.alreadyApproved,
          'this managed operation already approved one erase',
        );
      }
      if (boundary.sessionId != operation.sessionId ||
          boundary.connectionGeneration != operation.connectionGeneration ||
          boundary.durableMachineId != operation.durableMachineId) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.sessionMismatch,
          'the transport is no longer bound to the acknowledged session',
        );
      }
      operation.eraseApproved = true;
    };
  }

  FirmwareManagedApplyResult? _requireUnchanged(
    FirmwareManagedProposal proposal,
    FirmwareManagedMachineEvidence machine,
  ) {
    if (machine.sessionId != proposal.sessionId) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.sessionChanged,
        'the machine session changed since this candidate was acknowledged',
      );
    }
    if (machine.connectionGeneration != proposal.connectionGeneration) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.connectionGenerationChanged,
        'the connection generation changed since this candidate was '
        'acknowledged',
      );
    }
    if (machine.family != proposal.target.family ||
        machine.knownModel != proposal.target.model ||
        _durableIdentity(machine.durableMachineId) !=
            proposal.target.durableMachineId) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.machineChanged,
        'the machine identity changed since this candidate was acknowledged',
      );
    }
    final artifact = proposal.package.artifact;
    final assessment = _assess(artifact, machine);
    if (assessment == null) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.invalidCompatibilityAssessment,
        'the injected compatibility evaluator returned a malformed assessment',
      );
    }
    final blocked = _blockedBy(assessment);
    if (blocked != null) {
      return _rejectedApply(
        blocked.rejection == FirmwareManagedProposalRejection.knownIncompatible
            ? FirmwareManagedApplyRejection.knownIncompatible
            : FirmwareManagedApplyRejection.unsupportedTarget,
        blocked.detail ?? 'the target is no longer supported',
      );
    }
    final warnings = _warnings(artifact, machine, assessment.unknownCodes);
    if (warnings == null) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.invalidCompatibilityAssessment,
        'the evaluated warning facts exceed $firmwareManagedMaxWarningCodes '
        'codes',
      );
    }
    if (!_sameCodes(warnings, proposal.warningCodes) ||
        machine.installedBuild != proposal.installedBuild ||
        _normalizedSourceCommit(machine.installedSourceCommit) !=
            proposal.installedSourceCommit ||
        machine.installedSourceDirty != proposal.installedSourceDirty ||
        !_sameCodes(
          _validatedCodes(assessment.reasonCodes),
          proposal.compatibilityReasonCodes,
        ) ||
        !_sameCodes(
          _validatedCodes(assessment.unknownCodes),
          proposal.compatibilityUnknownCodes,
        )) {
      return _rejectedApply(
        FirmwareManagedApplyRejection.warningsChanged,
        'the installed readback, compatibility or warning facts changed since '
        'this candidate was acknowledged',
      );
    }
    return null;
  }

  FirmwareManagedProposalResult? _requireEligibleMachine(
    FirmwareManagedMachineEvidence machine,
    FirmwareReleaseArtifact artifact,
  ) {
    final family = machine.family;
    final model = machine.knownModel;
    if (family == null || model == null) {
      return FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.machineNotIdentified,
        'the machine did not report a family and model',
      );
    }
    if (family != artifact.machineFamily) {
      return FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.wrongMachineFamily,
        'the machine family "${family.wireName}" does not match the candidate '
        'family "${artifact.machineFamily.wireName}"',
      );
    }
    if (!artifact.supportedModels.contains(model)) {
      return FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.modelNotSupported,
        'the candidate does not declare model "$model"',
      );
    }
    return null;
  }

  FirmwareManagedProposalResult? _blockedBy(
    FirmwareManagedCompatibilityAssessment assessment,
  ) => switch (assessment.outcome) {
    FirmwareManagedCompatibility.compatible => null,
    FirmwareManagedCompatibility.incompatible =>
      FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.knownIncompatible,
        _restrictionDetail(assessment.reasonCodes),
      ),
    FirmwareManagedCompatibility.unsupportedTarget =>
      FirmwareManagedProposalResult.rejected(
        FirmwareManagedProposalRejection.unsupportedTarget,
        _restrictionDetail(assessment.reasonCodes),
      ),
  };

  String _restrictionDetail(List<String> reasonCodes) {
    final codes = _validatedCodes(reasonCodes);
    return codes.isEmpty
        ? 'the target is not supported by this candidate'
        : 'the target is not supported by this candidate '
              '(${codes.join(', ')})';
  }

  /// Evidence already recorded for [target], classified by what it allows.
  ///
  /// Only a terminal verified activation is passable: the store supersedes that
  /// exact record when this operation's intent is written, and every other state
  /// keeps a new proposal refused.
  _PriorEvidence _priorEvidence(FirmwareActivationTarget target) {
    switch (_activationStore.readForTarget(target)) {
      case FirmwareActivationMissing():
        return const _PriorEvidence();
      case FirmwareActivationFound(:final record):
        if (record.state == FirmwareActivationState.verifiedActive) {
          return _PriorEvidence(terminal: record);
        }
        return _PriorEvidence(
          rejection: FirmwareManagedProposalRejection.pendingOperationExists,
          detail:
              'machine activation evidence for "${record.operationId}" is '
              'recorded as ${record.state.wireName} and this slice has no way to '
              'resolve it',
        );
      case FirmwareActivationUnreadable(:final problem):
        return _PriorEvidence(
          rejection: FirmwareManagedProposalRejection.durableStateUnreadable,
          detail: problem.code,
        );
    }
  }

  FirmwareActivationTarget _targetFor(FirmwareManagedMachineEvidence machine) =>
      FirmwareActivationTarget(
        family: machine.family!,
        model: machine.knownModel!,
        durableMachineId: _durableIdentity(machine.durableMachineId),
      );

  FirmwareManagedCompatibilityAssessment? _assess(
    FirmwareReleaseArtifact artifact,
    FirmwareManagedMachineEvidence machine,
  ) {
    final assessment = _compatibilityEvaluator.evaluate(
      artifact: artifact,
      machine: machine,
    );
    if (!_areValidCodes(assessment.reasonCodes) ||
        !_areValidCodes(assessment.unknownCodes)) {
      return null;
    }
    return assessment;
  }

  List<String>? _warnings(
    FirmwareReleaseArtifact artifact,
    FirmwareManagedMachineEvidence machine,
    List<String> unknownCodes,
  ) {
    final codes = <String>{..._validatedCodes(unknownCodes)};
    final installedBuild = machine.installedBuild;
    if (installedBuild == null) {
      codes.add(FirmwareManagedWarningCode.installedBuildUnknown);
    } else if (artifact.build == installedBuild) {
      codes.add(FirmwareManagedWarningCode.reinstallSameBuild);
    } else if (artifact.build < installedBuild) {
      codes.add(FirmwareManagedWarningCode.downswitchLowerBuild);
    }
    final sourceCommit = _normalizedSourceCommit(machine.installedSourceCommit);
    if (sourceCommit == null || machine.installedSourceDirty == null) {
      codes.add(FirmwareManagedWarningCode.installedSourceReadbackUnknown);
    }
    if (_durableIdentity(machine.durableMachineId) == null) {
      codes.add(FirmwareManagedWarningCode.durableIdentityUnknown);
    }
    if (codes.length > firmwareManagedMaxWarningCodes) return null;
    return List<String>.unmodifiable(codes.toList()..sort());
  }

  String _newOperationId() {
    final factory = _operationIdFactory;
    if (factory != null) return factory();
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }
}

/// The ephemeral state of one operation. Every field is cleared from the service
/// when the operation finishes; none of it survives a restart.
final class _ManagedOperation {
  _ManagedOperation(this.operationId);

  final String operationId;

  FirmwareManagedProposal? proposal;
  FirmwareManagedAcknowledgement? acknowledgement;
  _CancellationFlag? cancellation;

  String sessionId = '';
  int connectionGeneration = -1;
  String? durableMachineId;
  bool dispatching = false;
  bool eraseApproved = false;
  bool intentRecorded = false;
  bool finished = false;

  void attach(FirmwareManagedProposal next) {
    proposal = next;
    sessionId = next.sessionId;
    connectionGeneration = next.connectionGeneration;
    durableMachineId = next.target.durableMachineId;
  }

  void arm() {
    dispatching = true;
    eraseApproved = false;
  }

  /// Stops this operation from approving any further erase while keeping what it
  /// already approved, so a late guard call cannot dispatch after the adapter
  /// reported.
  void disarm() {
    dispatching = false;
  }

  void finish() {
    finished = true;
    dispatching = false;
    cancellation = null;
  }
}

final class _CancellationFlag {
  _CancellationFlag(Future<void>? source) {
    source?.then((_) => _fired = true, onError: (Object _) => _fired = true);
  }

  bool _fired = false;

  bool get fired => _fired;
}

/// What the durable store already records for one target.
final class _PriorEvidence {
  const _PriorEvidence({this.terminal, this.rejection, this.detail});

  /// The terminal verified activation this machine holds, if any.
  final FirmwareActivationRecord? terminal;

  /// The rejection a new proposal has to report instead of being built.
  final FirmwareManagedProposalRejection? rejection;

  final String? detail;
}

/// What one attempted intent release established.
final class _IntentRelease {
  const _IntentRelease(this.outcome, this.rejection);

  final FirmwareManagedIntentCleanup outcome;
  final FirmwareActivationWriteRejection? rejection;
}

String _pinKey(FirmwareActivationPin pin) => [
  pin.releaseTag,
  pin.releaseId,
  pin.descriptorAssetId,
  pin.archiveAssetId,
  pin.expectedBuild,
  pin.descriptorByteLength,
  pin.descriptorSha256,
  pin.archiveSha256,
  pin.imageSha256,
  pin.sourceCommit,
].join('|');

String? _normalizedSourceCommit(String? reported) {
  final value = reported?.trim();
  return value == null || value.isEmpty ? null : value;
}

/// Whether the package the acquirer verified is pinned to exactly the candidate
/// that was requested.
///
/// The complete normalized pin is compared, so another release or asset
/// identity, another build, another image or archive digest or another source
/// commit is refused even when the returned package verified against its own
/// candidate. The immutable release and archive identity and the manifest are
/// compared too, because the pin does not carry them either, and so are the
/// release version and prerelease flag, because neither the pin nor archive
/// verification carries or validates them. Both candidates must agree with
/// their own descriptor about those two values, so one that only shares a
/// SemVer precedence with the release tag it names is refused as well.
bool _samePinnedCandidate(
  FirmwareActivationPin pin,
  FirmwareActivationPin verifiedPin,
  FirmwareReleaseCandidate requested,
  FirmwareVerifiedPackage verified,
) {
  final verifiedCandidate = verified.candidate;
  return _releaseMetadataMatchesDescriptor(verifiedCandidate) &&
      verifiedCandidate.releaseVersion == requested.releaseVersion &&
      verifiedCandidate.isPrerelease == requested.isPrerelease &&
      verifiedCandidate.repository == requested.repository &&
      verifiedCandidate.archiveUrl == requested.archiveUrl &&
      verifiedCandidate.descriptorUrl == requested.descriptorUrl &&
      _pinKey(verifiedPin) == _pinKey(pin) &&
      verified.manifest.isSemanticallyEqualTo(requested.descriptor.manifest);
}

/// Whether [candidate] agrees with the release tag and channel of its own
/// descriptor about the release version and the prerelease flag.
///
/// Version equality is semantic identity, not SemVer precedence: two versions
/// that differ only in build metadata are distinct releases.
bool _releaseMetadataMatchesDescriptor(FirmwareReleaseCandidate candidate) =>
    candidate.releaseVersion == candidate.descriptor.releaseVersion &&
    candidate.isPrerelease == candidate.channel.isPrerelease;

bool _sameCodes(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

bool _areValidCodes(List<String> codes) {
  if (codes.length > _maxEvaluatorCodesPerList) return false;
  final seen = <String>{};
  for (final code in codes) {
    if (code.length > _maxEvaluatorCodeLength) return false;
    if (!_evaluatorCodePattern.hasMatch(code)) return false;
    if (!seen.add(code)) return false;
  }
  return true;
}

List<String> _validatedCodes(List<String> codes) =>
    List<String>.unmodifiable(codes.toList()..sort());

String? _durableIdentity(String? reported) {
  final value = reported?.trim();
  if (value == null || value.isEmpty || value == _unknownDurableIdentity) {
    return null;
  }
  return value;
}

String _requireSessionId(String sessionId) {
  if (sessionId.trim().isEmpty) {
    throw ArgumentError.value(sessionId, 'sessionId', 'must be non-empty');
  }
  return sessionId;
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
