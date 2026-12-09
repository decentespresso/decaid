import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// How long one prepared preview stays valid.
const Duration firmwareOnlinePreviewLifetime = Duration(minutes: 2);

/// Source of one fresh, complete stream observation for a preview.
typedef FirmwareOnlineReleaseCheck = Future<FirmwareReleaseCheck> Function({
  required FirmwareReleaseFamily family,
  required FirmwareReleaseChannel channel,
});

const int _maxFieldLength = 200;
const int _maxOperationIdLength = 128;
const int _maxWarningCodeLength = 64;
final RegExp _digestPattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _warningCodePattern = RegExp(r'^[a-z][a-z0-9_]*$');

/// The exact candidate identity a metadata check publishes, as a client submits
/// it back for a preview. Parsing is strict: every published field must be
/// present with its published type, and any other field is refused.
final class FirmwareOnlineCandidateIdentity {
  const FirmwareOnlineCandidateIdentity._({
    required this.repository,
    required this.releaseId,
    required this.releaseTag,
    required this.releaseVersion,
    required this.family,
    required this.channel,
    required this.isPrerelease,
    required this.descriptorAssetId,
    required this.descriptorByteLength,
    required this.descriptorSha256,
    required this.archiveAssetId,
    required this.archiveByteLength,
    required this.archiveSha256,
  });

  static const Set<String> _keys = {
    'repository',
    'releaseId',
    'releaseTag',
    'releaseVersion',
    'machineFamily',
    'channel',
    'isPrerelease',
    'descriptorAssetId',
    'descriptorByteLength',
    'descriptorSha256',
    'archiveAssetId',
    'archiveByteLength',
    'archiveSha256',
  };

  final String repository;
  final int releaseId;
  final String releaseTag;
  final String releaseVersion;
  final FirmwareReleaseFamily family;
  final FirmwareReleaseChannel channel;
  final bool isPrerelease;
  final int descriptorAssetId;
  final int descriptorByteLength;
  final String descriptorSha256;
  final int archiveAssetId;
  final int archiveByteLength;
  final String archiveSha256;

  static FirmwareOnlineCandidateIdentity fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('candidate must be a JSON object');
    }
    final unknown = json.keys.where((key) => !_keys.contains(key)).toList()
      ..sort();
    if (unknown.isNotEmpty) {
      throw FormatException(
        'candidate has an unknown field: ${unknown.join(', ')}',
      );
    }
    final missing = _keys.where((key) => !json.containsKey(key)).toList()
      ..sort();
    if (missing.isNotEmpty) {
      throw FormatException(
        'candidate is missing a field: ${missing.join(', ')}',
      );
    }

    final familyName = _requireString(json, 'machineFamily');
    final family = FirmwareReleaseFamily.tryParse(familyName);
    if (family == null) {
      throw const FormatException('candidate.machineFamily is unsupported');
    }
    final channelName = _requireString(json, 'channel');
    final channel = FirmwareReleaseChannel.tryParse(channelName);
    if (channel == null) {
      throw const FormatException('candidate.channel is unsupported');
    }
    final releaseTag = _requireString(json, 'releaseTag');
    final FirmwareReleaseTag tag;
    try {
      tag = FirmwareReleaseTag.parse(releaseTag);
    } on FirmwareReleaseFormatException {
      throw const FormatException(
        'candidate.releaseTag is not a firmware release tag',
      );
    }
    if (tag.family != family || tag.channel != channel) {
      throw const FormatException(
        'candidate.releaseTag names another family or channel',
      );
    }
    final releaseVersionValue = _requireString(json, 'releaseVersion');
    final FirmwareReleaseVersion releaseVersion;
    try {
      releaseVersion = FirmwareReleaseVersion.parse(releaseVersionValue);
    } on FirmwareReleaseFormatException {
      throw const FormatException(
        'candidate.releaseVersion is not a release version',
      );
    }
    if (tag.releaseVersion.toString() != releaseVersion.toString()) {
      throw const FormatException(
        'candidate.releaseVersion disagrees with candidate.releaseTag',
      );
    }

    final isPrerelease = json['isPrerelease'];
    if (isPrerelease is! bool) {
      throw const FormatException('candidate.isPrerelease must be a boolean');
    }

    return FirmwareOnlineCandidateIdentity._(
      repository: _requireString(json, 'repository'),
      releaseId: _requirePositiveInt(json, 'releaseId'),
      releaseTag: releaseTag,
      releaseVersion: releaseVersion.toString(),
      family: family,
      channel: channel,
      isPrerelease: isPrerelease,
      descriptorAssetId: _requirePositiveInt(json, 'descriptorAssetId'),
      descriptorByteLength: _requirePositiveInt(json, 'descriptorByteLength'),
      descriptorSha256: _requireDigest(json, 'descriptorSha256'),
      archiveAssetId: _requirePositiveInt(json, 'archiveAssetId'),
      archiveByteLength: _requirePositiveInt(json, 'archiveByteLength'),
      archiveSha256: _requireDigest(json, 'archiveSha256'),
    );
  }

  /// Whether [candidate] is the very release this identity describes.
  bool matches(FirmwareReleaseCandidate candidate) =>
      repository == candidate.repository &&
      releaseId == candidate.releaseId &&
      releaseTag == candidate.releaseTag &&
      releaseVersion == candidate.releaseVersion.toString() &&
      family == candidate.family &&
      channel == candidate.channel &&
      isPrerelease == candidate.isPrerelease &&
      descriptorAssetId == candidate.descriptorAssetId &&
      descriptorByteLength == candidate.descriptorByteLength &&
      descriptorSha256 == candidate.descriptorSha256 &&
      archiveAssetId == candidate.archiveAssetId &&
      archiveByteLength == candidate.archiveByteLength &&
      archiveSha256 == candidate.archiveSha256;

  @override
  String toString() =>
      'FirmwareOnlineCandidateIdentity($releaseTag, $releaseId)';
}

enum FirmwareOnlinePreviewStatus {
  prepared,

  /// Refused for a stable reason code, with nothing written or dispatched.
  refused,

  /// No discovery source could answer, so nothing was observed or touched.
  unavailable,
}

/// Outcome of one [FirmwareOnlinePreviewService.prepare] call.
final class FirmwareOnlinePrepareResult {
  const FirmwareOnlinePrepareResult._({
    required this.status,
    this.preview,
    this.reason,
  });

  const FirmwareOnlinePrepareResult.prepared(FirmwareOnlinePreview preview)
    : this._(status: FirmwareOnlinePreviewStatus.prepared, preview: preview);

  const FirmwareOnlinePrepareResult.refused(String reason)
    : this._(status: FirmwareOnlinePreviewStatus.refused, reason: reason);

  const FirmwareOnlinePrepareResult.unavailable(String reason)
    : this._(status: FirmwareOnlinePreviewStatus.unavailable, reason: reason);

  final FirmwareOnlinePreviewStatus status;
  final FirmwareOnlinePreview? preview;

  /// Stable snake_case code, never remote text or an exception message.
  final String? reason;

  bool get isPrepared => status == FirmwareOnlinePreviewStatus.prepared;
}

/// One current preview, projected from the delegated proposal.
final class FirmwareOnlinePreview {
  FirmwareOnlinePreview._({
    required this.operationId,
    required this.candidate,
    required this.family,
    required this.model,
    required this.installedBuild,
    required this.expectedBuild,
    required this.compatibility,
    required List<String> warningCodes,
    required this.expiresAt,
  }) : warningCodes = List<String>.unmodifiable(warningCodes);

  /// Opaque identity of exactly this preview, never reused for another proposal.
  final String operationId;

  final FirmwareReleaseCandidate candidate;
  final FirmwareReleaseFamily family;
  final String model;
  final int? installedBuild;
  final int expectedBuild;
  final String compatibility;
  final List<String> warningCodes;
  final DateTime expiresAt;
}

enum FirmwareOnlineAbandonStatus { abandoned, refused, unavailable }

/// Outcome of one [FirmwareOnlinePreviewService.abandon] call.
final class FirmwareOnlineAbandonResult {
  const FirmwareOnlineAbandonResult._({
    required this.status,
    required this.operationId,
    this.reason,
  });

  const FirmwareOnlineAbandonResult.abandoned(String operationId)
    : this._(
        status: FirmwareOnlineAbandonStatus.abandoned,
        operationId: operationId,
      );

  const FirmwareOnlineAbandonResult.refused(String operationId, String reason)
    : this._(
        status: FirmwareOnlineAbandonStatus.refused,
        operationId: operationId,
        reason: reason,
      );

  const FirmwareOnlineAbandonResult.unavailable(
    String operationId,
    String reason,
  ) : this._(
        status: FirmwareOnlineAbandonStatus.unavailable,
        operationId: operationId,
        reason: reason,
      );

  final FirmwareOnlineAbandonStatus status;

  /// The operation id this request named, echoed unchanged.
  final String operationId;

  final String? reason;
}

/// One explicit confirmation of exactly the preview that was returned.
///
/// It carries no permission: it restates the preview's own operation id, the
/// candidate fields and the warning codes so a changed preview cannot be
/// confirmed with a stale one, and [userConfirmed] is the caller's record that a
/// user affirmed this exact preview. Nothing here authorizes a write on its own,
/// and no field can be defaulted, forced or minted by the client.
final class FirmwareOnlineConfirmation {
  FirmwareOnlineConfirmation({
    required this.operationId,
    required this.candidate,
    required List<String> warningCodes,
    required this.userConfirmed,
  }) : warningCodes = List<String>.unmodifiable(warningCodes);

  /// The operation id the preview returned, echoed unchanged.
  final String operationId;

  /// The candidate fields the preview returned, resubmitted unchanged.
  final FirmwareOnlineCandidateIdentity candidate;

  /// The warning codes the preview returned, each exactly once and in any
  /// order.
  final List<String> warningCodes;

  /// Whether a user explicitly affirmed installing exactly this preview.
  final bool userConfirmed;
}

enum FirmwareOnlineConfirmStatus {
  /// This attempt erased nothing: no pre-erase approval happened, so no write of
  /// this request reached the machine. Its durable transfer intent can still be
  /// unknown from this same attempt (`intent_write_indeterminate`), and an
  /// earlier attempt of the same operation may already have left indeterminate
  /// evidence behind, so a refusal is never proof that the operation has no
  /// durable evidence of its own.
  refused,

  /// The transfer is proven not to have erased: no pre-erase approval happened,
  /// so nothing was written to the machine. What happened to this operation's
  /// own durable intent is reported separately, and retained evidence still
  /// refuses a new preparation.
  notStarted,

  /// The machine may already have been erased, or the transfer finished after an
  /// approval without a durable staged record. The durable intent is retained,
  /// nothing is retried and no later replay of this operation is admitted.
  indeterminate,

  /// The package was verified and a durable staged record was written. The
  /// machine still has to be restarted or power cycled and read back, so this is
  /// never reported as the firmware running now.
  staged,
}

/// Outcome of one [FirmwareOnlinePreviewService.confirm] call.
final class FirmwareOnlineConfirmResult {
  const FirmwareOnlineConfirmResult._({
    required this.status,
    required this.operationId,
    this.reason,
    this.detail,
    this.activation,
    this.intentCleanup = FirmwareManagedIntentCleanup.retained,
    this.cleanupRejection,
  });

  const FirmwareOnlineConfirmResult.refused({
    required String operationId,
    required String reason,
    String? detail,
  }) : this._(
         status: FirmwareOnlineConfirmStatus.refused,
         operationId: operationId,
         reason: reason,
         detail: detail,
       );

  final FirmwareOnlineConfirmStatus status;

  /// The operation id this request named, echoed unchanged.
  final String operationId;

  /// Stable snake_case code: this library's own for a local refusal, the
  /// managed service's for anything the acknowledged apply decided, or this
  /// library's outcome code for a transfer that ran.
  final String? reason;

  /// Bounded adapter detail, never remote text and never an exception message.
  final String? detail;

  /// The durable record this attempt left behind, when one exists.
  final FirmwareActivationRecord? activation;

  /// What happened to this operation's own transfer intent.
  final FirmwareManagedIntentCleanup intentCleanup;

  /// Why an intent release was refused or could not be observed.
  final FirmwareActivationWriteRejection? cleanupRejection;

  bool get isStaged => status == FirmwareOnlineConfirmStatus.staged;
}

/// Codes a confirmation reports itself. A refusal decided by the acknowledged
/// managed apply reports that service's own stable code instead.
abstract final class FirmwareOnlineConfirmRefusal {
  /// The caller did not record an explicit user affirmation of this preview.
  static const String confirmationRequired = 'confirmation_required';

  /// The resubmitted candidate fields are not the ones the preview returned.
  static const String candidateMismatch = 'candidate_mismatch';

  /// The submitted warning codes are not exactly the previewed ones.
  static const String warningsMismatch = 'warnings_mismatch';

  /// The submitted warning codes contain a code twice.
  static const String warningsDuplicate = 'warnings_duplicate';

  /// A submitted warning code is not a well-formed bounded code.
  static const String warningsMalformed = 'warnings_malformed';

  /// A confirmed apply of this preview is already in flight.
  static const String confirmInProgress = 'confirm_in_progress';

  /// This preview's one confirmation was already submitted, so this exact
  /// preview cannot be acknowledged or applied a second time.
  static const String confirmAlreadySubmitted = 'confirm_already_submitted';

  /// The transfer stopped before any erase, so the machine was not written to.
  static const String transferNotStarted = 'transfer_not_started';

  /// The transfer's outcome is unknown, so this is not a safe-to-retry answer.
  static const String transferIndeterminate = 'transfer_indeterminate';

  /// The transfer verified but no staged record could be written.
  static const String stagedRecordRejected = 'staged_record_rejected';

  /// The acknowledged apply reported a fault it did not type itself.
  static const String applyFailed = 'apply_failed';
}

/// Refusal codes this library reports itself. Every other refusal code is the
/// delegated service's own stable code.
abstract final class FirmwareOnlinePreviewRefusal {
  /// No preview capability is installed, so nothing was observed or touched.
  static const String unconfigured = 'preview_unconfigured';

  /// The shared source threw or answered for another stream.
  static const String discoveryFailed = 'discovery_failed';

  /// The recheck did not complete, so it is not a current answer.
  static const String discoveryIncomplete = 'discovery_incomplete';

  /// The recheck could not reach the source.
  static const String discoveryUnavailable = 'discovery_unavailable';

  /// The stream completed and published no release.
  static const String noCandidatePublished = 'no_candidate_published';

  /// The fresh observation is not the candidate the request named.
  static const String candidateNotCurrent = 'candidate_not_current';

  /// Another preparation is still in flight.
  static const String previewInProgress = 'preview_in_progress';

  /// One preview is already current and must be abandoned first.
  static const String previewExists = 'preview_exists';

  /// The delegated preparation failed in a way it did not type itself.
  static const String prepareFailed = 'prepare_failed';

  /// The newest release on the stream was rejected, so no older one is used.
  static const String selectedReleaseMalformed = 'selected_release_malformed';

  /// The named operation is not the current preview.
  static const String unknownOperation = 'unknown_operation';

  /// The named operation's preview lifetime elapsed before this request.
  static const String expired = 'expired';

  /// A confirmation of the current preview is in flight, so the proposal it is
  /// about to apply cannot be released yet.
  static const String releaseInProgress = 'release_in_progress';
}

/// Owns at most one prepared preview, admits one confirmed apply of it and
/// abandons exactly the named operation.
///
/// Every eligibility, acquisition, verification, warning, ownership and
/// dispatch fact is the injected [FirmwareManagedProposalDelegate]'s, and
/// confirmation asks that same delegate to acknowledge and apply the proposal it
/// holds. This service keeps no durable state, writes and dispatches nothing
/// itself, and never retries or re-prepares.
final class FirmwareOnlinePreviewService {
  factory FirmwareOnlinePreviewService({
    required FirmwareOnlineReleaseCheck discovery,
    required FirmwareManagedProposalDelegate delegate,
    DateTime Function()? clock,
    Duration lifetime = firmwareOnlinePreviewLifetime,
  }) {
    if (lifetime <= Duration.zero) {
      throw ArgumentError.value(lifetime, 'lifetime', 'must be positive');
    }
    return FirmwareOnlinePreviewService._(
      discovery,
      delegate,
      clock ?? DateTime.now,
      lifetime,
    );
  }

  FirmwareOnlinePreviewService._(
    this._discovery,
    this._delegate,
    this._clock,
    this._lifetime,
  );

  final FirmwareOnlineReleaseCheck _discovery;
  final FirmwareManagedProposalDelegate _delegate;
  final DateTime Function() _clock;
  final Duration _lifetime;

  _LivePreview? _preview;
  bool _preparing = false;

  /// The one configured release source, shared with the metadata check.
  FirmwareOnlineReleaseCheck get releaseCheck => _discovery;

  /// Resolves [candidate] against a fresh complete observation and prepares one
  /// preview for the machine the injected delegate reads.
  Future<FirmwareOnlinePrepareResult> prepare({
    required FirmwareOnlineCandidateIdentity candidate,
  }) async {
    _expireIfNeeded();
    if (_preparing) {
      return const FirmwareOnlinePrepareResult.refused(
        FirmwareOnlinePreviewRefusal.previewInProgress,
      );
    }
    if (_preview != null) {
      return const FirmwareOnlinePrepareResult.refused(
        FirmwareOnlinePreviewRefusal.previewExists,
      );
    }

    _preparing = true;
    try {
      final FirmwareReleaseCheck check;
      try {
        check = await _discovery(
          family: candidate.family,
          channel: candidate.channel,
        );
      } on Object {
        return const FirmwareOnlinePrepareResult.unavailable(
          FirmwareOnlinePreviewRefusal.discoveryFailed,
        );
      }
      if (check.family != candidate.family ||
          check.channel != candidate.channel) {
        return const FirmwareOnlinePrepareResult.unavailable(
          FirmwareOnlinePreviewRefusal.discoveryFailed,
        );
      }
      switch (check.status) {
        case FirmwareReleaseCheckStatus.available:
          break;
        case FirmwareReleaseCheckStatus.nonePublished:
          return const FirmwareOnlinePrepareResult.refused(
            FirmwareOnlinePreviewRefusal.noCandidatePublished,
          );
        case FirmwareReleaseCheckStatus.incomplete:
          return FirmwareOnlinePrepareResult.refused(
            check.issue?.code ??
                FirmwareOnlinePreviewRefusal.discoveryIncomplete,
          );
        case FirmwareReleaseCheckStatus.unavailable:
          return FirmwareOnlinePrepareResult.refused(
            check.issue?.code ??
                FirmwareOnlinePreviewRefusal.discoveryUnavailable,
          );
        case FirmwareReleaseCheckStatus.failed:
          return FirmwareOnlinePrepareResult.refused(
            check.issue?.code ??
                FirmwareOnlinePreviewRefusal.selectedReleaseMalformed,
          );
      }

      final observed = check.candidate;
      if (observed == null || !candidate.matches(observed)) {
        return const FirmwareOnlinePrepareResult.refused(
          FirmwareOnlinePreviewRefusal.candidateNotCurrent,
        );
      }

      final FirmwareManagedProposalResult prepared;
      try {
        prepared = await _delegate.prepare(candidate: observed);
      } on Object {
        return const FirmwareOnlinePrepareResult.refused(
          FirmwareOnlinePreviewRefusal.prepareFailed,
        );
      }
      final proposal = prepared.proposal;
      if (!prepared.isReady || proposal == null) {
        return FirmwareOnlinePrepareResult.refused(
          prepared.rejection?.code ??
              FirmwareOnlinePreviewRefusal.prepareFailed,
        );
      }

      final preview = FirmwareOnlinePreview._(
        operationId: proposal.operationId,
        candidate: proposal.candidate,
        family: proposal.family,
        model: proposal.target.model,
        installedBuild: proposal.installedBuild,
        expectedBuild: proposal.expectedBuild,
        compatibility: proposal.compatibilityUnknownCodes.isEmpty
            ? 'compatible'
            : 'compatible_with_unknowns',
        warningCodes: proposal.warningCodes,
        expiresAt: _clock().add(_lifetime),
      );
      _preview = _LivePreview(proposal: proposal, expiresAt: preview.expiresAt);
      return FirmwareOnlinePrepareResult.prepared(preview);
    } finally {
      _preparing = false;
    }
  }

  /// Admits exactly one confirmation of the current preview and delegates the
  /// apply to the same service that holds it.
  ///
  /// Everything this call decides locally is decided before the first await: the
  /// operation id, the resubmitted candidate fields, the explicit user
  /// affirmation and the submitted warning codes are all compared with the
  /// preview this service holds, so an absent, superseded, expired, changed or
  /// already-consumed operation is refused without the delegate, the store or an
  /// uploader being touched. Admitting is one local claim on exactly this
  /// preview: it is marked in flight before the first await, so a second caller
  /// is refused here whatever the delegate does next, and the preview is marked
  /// consumed for good once one acknowledgement was submitted. Neither an
  /// abandonment nor the preview deadline can release that exact preview until
  /// the claim settles, and no submitted claim is ever repeated, whether it
  /// reported a staged record, a proven no-start, an indeterminate outcome or a
  /// delegated fault. The acknowledged apply runs on the
  /// same instance, which re-reads the machine, persists the intent, arms the
  /// pre-erase guard and stages only a verified transfer. Nothing is re-prepared,
  /// reselected, reacquired or retried, and a release published while the apply
  /// runs cannot retarget the pinned operation.
  ///
  /// [cancellation] is observed by that one apply only, through its own
  /// per-operation signal. It refuses the erase only while it has fired before
  /// the pre-erase guard approves; once that guard has approved it stops nothing
  /// and the outcome is reported as indeterminate. It cannot touch a successor
  /// operation, a raw or bundled upload, or another operation's dispatch.
  Future<FirmwareOnlineConfirmResult> confirm({
    required FirmwareOnlineConfirmation confirmation,
    Future<void>? cancellation,
  }) async {
    final operationId = confirmation.operationId;
    final rejectedId = _requireOperationId(operationId);
    if (rejectedId != null) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: rejectedId,
      );
    }
    if (confirmation.warningCodes.any((code) => !_isWarningCode(code))) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.warningsMalformed,
      );
    }
    if (confirmation.warningCodes.toSet().length !=
        confirmation.warningCodes.length) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.warningsDuplicate,
      );
    }

    final expiredOperationId = _expireIfNeeded();
    final current = _preview;
    if (current == null) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: expiredOperationId == operationId
            ? FirmwareOnlinePreviewRefusal.expired
            : FirmwareOnlinePreviewRefusal.unknownOperation,
      );
    }
    if (current.proposal.operationId != operationId) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlinePreviewRefusal.unknownOperation,
      );
    }
    if (!confirmation.candidate.matches(current.proposal.candidate)) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.candidateMismatch,
      );
    }
    if (!confirmation.userConfirmed) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.confirmationRequired,
      );
    }
    if (!_sameWarningCodes(
      confirmation.warningCodes,
      current.proposal.warningCodes,
    )) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.warningsMismatch,
      );
    }
    if (current.claiming) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.confirmInProgress,
      );
    }
    switch (_delegate.proposalState(current.proposal)) {
      case FirmwareManagedProposalState.absent:
        _dropLocal(current);
        return FirmwareOnlineConfirmResult.refused(
          operationId: operationId,
          reason: FirmwareOnlinePreviewRefusal.unknownOperation,
        );
      case FirmwareManagedProposalState.applying:
        return FirmwareOnlineConfirmResult.refused(
          operationId: operationId,
          reason: FirmwareOnlineConfirmRefusal.confirmInProgress,
        );
      case FirmwareManagedProposalState.current:
        break;
    }
    if (current.consumed) {
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: FirmwareOnlineConfirmRefusal.confirmAlreadySubmitted,
      );
    }

    var submitted = false;
    current.claiming = true;
    try {
      final FirmwareManagedAcknowledgement acknowledgement;
      try {
        acknowledgement = _delegate.acknowledge(current.proposal);
      } on StateError {
        return FirmwareOnlineConfirmResult.refused(
          operationId: operationId,
          reason: FirmwareOnlineConfirmRefusal.confirmInProgress,
        );
      }
      submitted = true;
      final FirmwareManagedApplyResult applied;
      try {
        applied = await _delegate.apply(
          proposal: current.proposal,
          acknowledgement: acknowledgement,
          cancellation: cancellation,
        );
      } on Object catch (error) {
        return FirmwareOnlineConfirmResult._(
          status: FirmwareOnlineConfirmStatus.indeterminate,
          operationId: operationId,
          reason: FirmwareOnlineConfirmRefusal.applyFailed,
          detail: 'apply_failed: ${error.runtimeType}',
        );
      }
      return _confirmOutcome(operationId, applied);
    } finally {
      current.claiming = false;
      if (submitted) current.consumed = true;
      _settleClaim(current);
    }
  }

  /// Projects one acknowledged apply onto what a confirmation can truthfully
  /// report: a refusal that dispatched nothing, a proven no-start, an outcome
  /// the machine may already have been erased for, or a staged record that still
  /// awaits a fresh readback.
  FirmwareOnlineConfirmResult _confirmOutcome(
    String operationId,
    FirmwareManagedApplyResult applied,
  ) {
    switch (applied.status) {
      case FirmwareManagedApplyStatus.rejected:
        return FirmwareOnlineConfirmResult.refused(
          operationId: operationId,
          reason:
              applied.rejection?.code ??
              FirmwareOnlineConfirmRefusal.applyFailed,
          detail: applied.detail,
        );
      case FirmwareManagedApplyStatus.notStarted:
        return FirmwareOnlineConfirmResult._(
          status: FirmwareOnlineConfirmStatus.notStarted,
          operationId: operationId,
          reason: FirmwareOnlineConfirmRefusal.transferNotStarted,
          detail: applied.detail,
          activation: applied.activation,
          intentCleanup: applied.intentCleanup,
          cleanupRejection: applied.cleanupRejection,
        );
      case FirmwareManagedApplyStatus.stagedWriteRejected:
        return FirmwareOnlineConfirmResult._(
          status: FirmwareOnlineConfirmStatus.indeterminate,
          operationId: operationId,
          reason: FirmwareOnlineConfirmRefusal.stagedRecordRejected,
          detail: applied.detail,
          activation: applied.activation,
          intentCleanup: applied.intentCleanup,
          cleanupRejection: applied.cleanupRejection,
        );
      case FirmwareManagedApplyStatus.indeterminate:
        return FirmwareOnlineConfirmResult._(
          status: FirmwareOnlineConfirmStatus.indeterminate,
          operationId: operationId,
          reason: FirmwareOnlineConfirmRefusal.transferIndeterminate,
          detail: applied.detail,
          activation: applied.activation,
          intentCleanup: applied.intentCleanup,
          cleanupRejection: applied.cleanupRejection,
        );
      case FirmwareManagedApplyStatus.staged:
        return FirmwareOnlineConfirmResult._(
          status: FirmwareOnlineConfirmStatus.staged,
          operationId: operationId,
          detail: applied.detail,
          activation: applied.activation,
          intentCleanup: applied.intentCleanup,
          cleanupRejection: applied.cleanupRejection,
        );
    }
  }

  /// Abandons exactly the proposal whose operation id is [operationId].
  ///
  /// The current preview is abandoned only when its own id equals the one
  /// named, so a repeated, expired or unrelated id cannot touch a replacement.
  /// Only a proposal the delegate actually discarded is reported as
  /// `abandoned`; one it no longer holds frees this slot and is refused like any
  /// other unknown operation, and one whose confirmation is in flight is refused
  /// with nothing released.
  FirmwareOnlineAbandonResult abandon({required String operationId}) {
    final rejected = _requireOperationId(operationId);
    if (rejected != null) {
      return FirmwareOnlineAbandonResult.refused(operationId, rejected);
    }
    final expiredOperationId = _expireIfNeeded();
    final current = _preview;
    if (current == null) {
      return FirmwareOnlineAbandonResult.refused(
        operationId,
        expiredOperationId == operationId
            ? FirmwareOnlinePreviewRefusal.expired
            : FirmwareOnlinePreviewRefusal.unknownOperation,
      );
    }
    if (current.proposal.operationId != operationId) {
      return FirmwareOnlineAbandonResult.refused(
        operationId,
        FirmwareOnlinePreviewRefusal.unknownOperation,
      );
    }
    return switch (_release(current)) {
      _ReleaseOutcome.released => FirmwareOnlineAbandonResult.abandoned(
        operationId,
      ),
      _ReleaseOutcome.gone => FirmwareOnlineAbandonResult.refused(
        operationId,
        FirmwareOnlinePreviewRefusal.unknownOperation,
      ),
      _ReleaseOutcome.refused => FirmwareOnlineAbandonResult.refused(
        operationId,
        FirmwareOnlinePreviewRefusal.releaseInProgress,
      ),
    };
  }

  /// Applies the fixed deadline before the next operation. A read never does.
  ///
  /// Only a proposal the delegate actually discarded is reported as the expired
  /// operation, so a deadline that finds nothing left to release does not claim
  /// to have expired anything.
  String? _expireIfNeeded() {
    final current = _preview;
    if (current == null) return null;
    if (_clock().isBefore(current.expiresAt)) return null;
    return _release(current) == _ReleaseOutcome.released
        ? current.proposal.operationId
        : null;
  }

  /// Releases exactly [current]'s proposal and reports what that established.
  ///
  /// A preview whose confirmation is in flight is refused, so neither an
  /// abandonment nor the deadline can release the proposal an admitted claim is
  /// about to apply. Only a conclusive outcome clears the preview slot: a release
  /// the delegate refuses leaves the preview current, so a busy operation is
  /// never reported as released.
  _ReleaseOutcome _release(_LivePreview current) {
    if (current.claiming) return _ReleaseOutcome.refused;
    switch (_delegate.proposalState(current.proposal)) {
      case FirmwareManagedProposalState.absent:
        _preview = null;
        return _ReleaseOutcome.gone;
      case FirmwareManagedProposalState.applying:
        return _ReleaseOutcome.refused;
      case FirmwareManagedProposalState.current:
        try {
          _delegate.discard(current.proposal);
        } on StateError {
          return _ReleaseOutcome.refused;
        }
        _preview = null;
        return _ReleaseOutcome.released;
    }
  }

  /// Settles one finished claim on [current] without ever un-consuming it.
  ///
  /// Clears this slot only when the delegate no longer holds the proposal, so a
  /// released preview is reported as gone. A still-held proposal keeps its
  /// consumed state, so the identical preview stays unconfirmable while an
  /// explicit abandonment of that exact operation remains possible.
  void _settleClaim(_LivePreview current) {
    if (_delegate.proposalState(current.proposal) !=
        FirmwareManagedProposalState.absent) {
      return;
    }
    _dropLocal(current);
  }

  void _dropLocal(_LivePreview current) {
    if (identical(_preview, current)) _preview = null;
  }

  String? _requireOperationId(String operationId) {
    if (operationId.isEmpty || operationId.length > _maxOperationIdLength) {
      return FirmwareOnlinePreviewRefusal.unknownOperation;
    }
    return null;
  }
}

final class _LivePreview {
  _LivePreview({required this.proposal, required this.expiresAt});

  final FirmwareManagedProposal proposal;
  final DateTime expiresAt;

  /// Whether one confirmation of this preview is being admitted right now.
  ///
  /// Set synchronously before an acknowledgement is minted and cleared when that
  /// claim settles, so abandonment, the deadline and a second confirmation are
  /// all refused here without relying on the delegate's own admission.
  bool claiming = false;

  /// Whether one acknowledgement of this preview was already submitted.
  ///
  /// Once set it stays set, so this exact preview never mints or applies again,
  /// whatever its delegated apply reported or threw.
  bool consumed = false;
}

enum _ReleaseOutcome {
  /// The delegate discarded the proposal.
  released,

  /// The delegate no longer holds the proposal, so nothing was left to release.
  gone,

  /// The delegate refused to discard a proposal it still holds, or a
  /// confirmation of that preview is in flight.
  refused,
}

bool _isWarningCode(String code) =>
    code.length <= _maxWarningCodeLength && _warningCodePattern.hasMatch(code);

/// Whether [submitted] names exactly the warning [proposed] codes, each once.
///
/// The order a caller sends is not significant; a missing, additional or
/// changed code is.
bool _sameWarningCodes(List<String> submitted, List<String> proposed) {
  if (submitted.length != proposed.length) return false;
  final proposedSet = proposed.toSet();
  return submitted.every(proposedSet.contains);
}

String _requireString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty || value.length > _maxFieldLength) {
    throw FormatException('candidate.$key must be a bounded non-empty string');
  }
  return value;
}

int _requirePositiveInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! int || value <= 0) {
    throw FormatException('candidate.$key must be a positive integer');
  }
  return value;
}

String _requireDigest(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || !_digestPattern.hasMatch(value)) {
    throw FormatException('candidate.$key must be a lowercase SHA-256 digest');
  }
  return value;
}
