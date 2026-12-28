import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/services/firmware/bengle_firmware_release.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const Key managedFirmwareEntryKey = Key('machine-info-managed-firmware');
const Key managedFirmwareCheckKey = Key('managed-install-check');
const Key managedFirmwareCandidateKey = Key('managed-install-candidate');
const Key managedFirmwarePrepareKey = Key('managed-install-prepare');
const Key managedFirmwareAcknowledgeKey = Key('managed-install-acknowledge');
const Key managedFirmwareConfirmKey = Key('managed-install-confirm');
const Key managedFirmwareCancelPreviewKey = Key(
  'managed-install-cancel-preview',
);
const Key managedFirmwareCloseKey = Key('managed-install-close');
const Key managedFirmwareBusyKey = Key('managed-install-busy');

final class FirmwareManagedInstallTarget {
  const FirmwareManagedInstallTarget({
    required this.family,
    required this.model,
    required this.sessionId,
    this.serial,
  });

  final FirmwareReleaseFamily family;
  final String model;
  final String sessionId;

  /// Durable identity the machine itself reported for this connection, or null
  /// when it reported none. Absent evidence, never a placeholder.
  final String? serial;
}

final class FirmwareManagedInstallBinding {
  const FirmwareManagedInstallBinding({
    required this.machine,
    required this.client,
  });

  final De1Interface machine;
  final FirmwareManagedInstallClient client;
}

typedef FirmwareManagedInstallBindingBuilder =
    FirmwareManagedInstallBinding? Function(
      De1Interface machine,
      FirmwareReleaseChannel channel,
    );

abstract interface class FirmwareManagedInstallClient {
  FirmwareManagedInstallTarget? get target;

  Future<FirmwareReleaseCheck> check();

  Future<FirmwareOnlinePrepareResult> prepare({
    required FirmwareOnlineCandidateIdentity candidate,
  });

  Future<FirmwareOnlineConfirmResult> confirm({
    required FirmwareOnlineConfirmation confirmation,
    void Function(double progress)? onProgress,
  });

  FirmwareOnlineAbandonResult abandon({required String operationId});
}

/// Read-only evidence a client observed about the machine it is bound to.
///
/// Every value is an observation the client already made. Nothing here is
/// evidence for an install, and nothing here authorizes a write.
final class FirmwareManagedInstallReadback {
  const FirmwareManagedInstallReadback({
    this.serial,
    this.installedBuild,
    this.sourceCommit,
    this.sourceDirty,
    this.boundSerial,
    this.note,
    this.verified,
  });

  /// Durable identity the machine reports right now, or null when absent.
  final String? serial;

  /// Installed build the machine reports right now, or null when absent.
  final int? installedBuild;

  /// Source revision prefix the machine reports right now, or null.
  final String? sourceCommit;

  /// Whether that reported source was a clean tree, or null when unknown.
  final bool? sourceDirty;

  /// The durable identity this screen's attempt is bound to, when it is known
  /// and differs from what the machine reports now.
  final String? boundSerial;

  /// One sentence about the last observation, or null when there is nothing to
  /// say.
  final String? note;

  /// The verified running identity of one staged install, when a fresh
  /// post-restart readback already matched it.
  final FirmwareManagedInstallVerifiedRunning? verified;
}

/// Evidence that a fresh post-restart readback matched exactly one durable
/// staged install on this machine. It is not a claim that the machine runs this
/// firmware now; it records that such a readback was observed.
final class FirmwareManagedInstallVerifiedRunning {
  const FirmwareManagedInstallVerifiedRunning({
    required this.releaseTag,
    required this.build,
    required this.sourceCommit,
    required this.sourceClean,
    required this.afterRestart,
  });

  final String releaseTag;
  final int build;
  final String sourceCommit;
  final bool sourceClean;

  /// Whether the readback was placed after a process restart rather than a
  /// reconnect of the same process, or null when the verification was already on
  /// record before this observation.
  final bool? afterRestart;
}

/// A client that also reports what it observed about the bound machine.
///
/// [observe] reads the machine again and refreshes [readback]. It writes nothing,
/// dispatches nothing and never prompts.
abstract interface class FirmwareManagedInstallReadbackSource {
  FirmwareManagedInstallReadback? get readback;

  Future<void> observe();
}

/// A client that establishes its own target from the first fresh observation.
///
/// Such a client is offered before the machine has identified itself, so the
/// entry stays available when the view is built before the identity arrives. Its
/// target is refused, never guessed, until one observation produced it.
abstract interface class FirmwareManagedInstallEarlyEntry {}

FirmwareManagedInstallClient? managedInstallClientFor(
  FirmwareManagedInstallBinding? binding,
  De1Interface machine,
) {
  if (binding == null || !identical(binding.machine, machine)) return null;
  final target = binding.client.target;
  if (target == null) {
    return binding.client is FirmwareManagedInstallEarlyEntry
        ? binding.client
        : null;
  }
  return _supportedManagedInstallFamily(target.family) ? binding.client : null;
}

bool _supportedManagedInstallFamily(FirmwareReleaseFamily family) =>
    family == FirmwareReleaseFamily.de1 ||
    family == FirmwareReleaseFamily.bengle;

class FirmwareManagedInstallDialog extends StatefulWidget {
  const FirmwareManagedInstallDialog({
    super.key,
    required this.client,
    this.isBeta = false,
  });

  final FirmwareManagedInstallClient client;
  final bool isBeta;

  @override
  State<FirmwareManagedInstallDialog> createState() =>
      _FirmwareManagedInstallDialogState();
}

class _FirmwareManagedInstallDialogState
    extends State<FirmwareManagedInstallDialog> {
  FirmwareManagedInstallTarget? _boundTarget;
  bool _checking = false;
  bool _checkFailed = false;
  FirmwareReleaseCheck? _checked;
  FirmwareReleaseCandidate? _selected;
  bool _preparing = false;
  String? _prepareRefusal;
  FirmwareOnlinePreview? _preview;
  FirmwareOnlineCandidateIdentity? _requested;
  bool _acknowledged = false;
  bool _confirming = false;
  bool _confirmSubmitted = false;
  bool _confirmUnknown = false;
  FirmwareOnlineConfirmResult? _outcome;
  bool _targetChanged = false;
  bool _targetUnknown = false;
  bool _closed = false;
  FirmwareManagedInstallReadbackSource? _readbackSource;
  final FirmwareUploadProgress _uploadProgress = FirmwareUploadProgress();

  bool get _busy => _checking || _preparing || _confirming;

  /// Adopts the target a fresh observation established and reports whether this
  /// screen is still working on the machine it started on.
  ///
  /// A screen that had no target when it opened adopts the one the first
  /// observation produced; from then on any change of family, model, session or
  /// reported serial is a different machine.
  bool _settleTarget() {
    final current = widget.client.target;
    final bound = _boundTarget;
    if (bound == null) {
      _boundTarget = current;
      return current != null;
    }
    if (current == null) return false;
    return current.family == bound.family &&
        current.model == bound.model &&
        current.sessionId == bound.sessionId &&
        current.serial == bound.serial;
  }

  @override
  void initState() {
    super.initState();
    _boundTarget = widget.client.target;
    final client = widget.client;
    if (client is FirmwareManagedInstallReadbackSource) {
      final source = client as FirmwareManagedInstallReadbackSource;
      _readbackSource = source;
      unawaited(_observeReadback(source));
    }
  }

  Future<void> _observeReadback(
    FirmwareManagedInstallReadbackSource source,
  ) async {
    try {
      await source.observe();
    } on Object {
      return;
    }
    if (!mounted || _closed) return;
    setState(() {});
  }

  @override
  void dispose() {
    _closed = true;
    final preview = _preview;
    if (preview != null && !_confirmSubmitted) {
      widget.client.abandon(operationId: preview.operationId);
    }
    _uploadProgress.dispose();
    super.dispose();
  }

  Future<void> _startCheck() async {
    if (_busy || _preview != null || _outcome != null) return;
    setState(() {
      _checking = true;
      _checkFailed = false;
      _checked = null;
      _selected = null;
      _prepareRefusal = null;
      _targetChanged = false;
    });
    final FirmwareReleaseCheck checked;
    try {
      checked = await widget.client.check();
    } on Object {
      if (!mounted || _closed) return;
      setState(() {
        _checking = false;
        _checkFailed = true;
      });
      return;
    }
    if (!mounted || _closed) return;
    setState(() {
      _checking = false;
      if (!_settleTarget()) {
        _targetUnknown = widget.client.target == null;
        _targetChanged = !_targetUnknown;
        return;
      }
      _targetUnknown = false;
      _checked = checked;
    });
  }

  Future<void> _prepare() async {
    final candidate = _selected;
    if (candidate == null || _busy || _preview != null || _outcome != null) {
      return;
    }
    if (!_settleTarget()) {
      setState(() {
        _selected = null;
        _targetUnknown = widget.client.target == null;
        _targetChanged = !_targetUnknown;
      });
      return;
    }
    final requested = _identityOf(candidate);
    setState(() {
      _preparing = true;
      _prepareRefusal = null;
      _targetChanged = false;
    });
    final FirmwareOnlinePrepareResult prepared;
    try {
      prepared = await widget.client.prepare(candidate: requested);
    } on Object {
      if (!mounted || _closed) return;
      setState(() {
        _preparing = false;
        _prepareRefusal = context.l10n.theInstallCouldNotBePrepared;
      });
      return;
    }
    final preview = prepared.preview;
    if (!mounted || _closed) {
      if (preview != null) {
        widget.client.abandon(operationId: preview.operationId);
      }
      return;
    }
    if (!prepared.isPrepared || preview == null) {
      setState(() {
        _preparing = false;
        _selected = null;
        _prepareRefusal = context.l10n.couldNotPrepareThisUpdateNothingWas;
      });
      return;
    }
    final targetMoved = !_settleTarget();
    if (targetMoved || !_preparedMatches(preview, requested)) {
      _dropPreview(preview, targetMoved: targetMoved);
      return;
    }
    setState(() {
      _preparing = false;
      _preview = preview;
      _requested = requested;
      _acknowledged = false;
      _selected = null;
    });
  }

  bool _preparedMatches(
    FirmwareOnlinePreview preview,
    FirmwareOnlineCandidateIdentity requested,
  ) {
    final bound = _boundTarget;
    if (bound == null) return false;
    return requested.matches(preview.candidate) &&
        preview.family == bound.family &&
        preview.model == bound.model;
  }

  void _dropPreview(
    FirmwareOnlinePreview preview, {
    required bool targetMoved,
  }) {
    widget.client.abandon(operationId: preview.operationId);
    setState(() {
      _preparing = false;
      _preview = null;
      _requested = null;
      _acknowledged = false;
      _selected = null;
      if (targetMoved) {
        _targetChanged = true;
      } else {
        _prepareRefusal = context.l10n.noInstallWasStartedThePreparedRelease;
      }
    });
  }

  void _cancelPreview() {
    final preview = _preview;
    if (preview == null || _busy || _confirmSubmitted) return;
    setState(() {
      _preview = null;
      _requested = null;
      _acknowledged = false;
    });
    widget.client.abandon(operationId: preview.operationId);
  }

  Future<void> _confirm() async {
    final preview = _preview;
    if (preview == null || _busy || _confirmSubmitted || _outcome != null) {
      return;
    }
    if (preview.warningCodes.isNotEmpty && !_acknowledged) return;
    final requested = _requested;
    final targetMoved = !_settleTarget();
    if (targetMoved || requested == null) {
      _dropPreview(preview, targetMoved: targetMoved);
      return;
    }
    if (!_preparedMatches(preview, requested)) {
      _dropPreview(preview, targetMoved: false);
      return;
    }
    _confirmSubmitted = true;
    setState(() {
      _confirming = true;
      _confirmUnknown = false;
    });
    final FirmwareOnlineConfirmResult outcome;
    try {
      outcome = await widget.client.confirm(
        confirmation: FirmwareOnlineConfirmation(
          operationId: preview.operationId,
          candidate: requested,
          warningCodes: preview.warningCodes,
          userConfirmed: true,
        ),
        onProgress: _reportUploadProgress,
      );
    } on Object {
      if (!mounted || _closed) return;
      setState(() {
        _confirming = false;
        _confirmUnknown = true;
      });
      return;
    }
    if (!mounted || _closed) return;
    setState(() {
      _confirming = false;
      _outcome = outcome;
    });
  }

  void _reportUploadProgress(double progress) {
    if (_closed || !mounted || !_confirming) return;
    _uploadProgress.report(progress);
  }

  void _close() {
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final preview = _preview;
    final needsAcknowledgement =
        preview != null && preview.warningCodes.isNotEmpty;
    final installable =
        preview != null &&
        _requested != null &&
        !_confirming &&
        !_confirmSubmitted &&
        (!needsAcknowledgement || _acknowledged);
    return ShadDialog(
      title: Text(
        widget.isBeta ? context.l10n.betaFirmware : context.l10n.stableFirmware,
      ),
      actions: [
        ShadButton.outline(
          key: managedFirmwareCloseKey,
          onPressed: _close,
          child: Text(context.l10n.close),
        ),
        if (preview != null && !_confirmSubmitted)
          ShadButton(
            key: managedFirmwareConfirmKey,
            onPressed: installable ? _confirm : null,
            child: Text(context.l10n.installNow),
          ),
      ],
      child: SizedBox(
        width: 420,
        child: _confirming
            ? _uploadContent(theme, preview)
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: _content(theme),
                ),
              ),
      ),
    );
  }

  Widget _uploadContent(ShadThemeData theme, FirmwareOnlinePreview? preview) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FirmwareUploadProgressView(progress: _uploadProgress),
        if (preview != null)
          _caption(
            theme,
            context.l10n.releaseBuild(
              preview.candidate.releaseVersion,
              preview.expectedBuild,
              preview.model,
              preview.family.wireName,
            ),
          ),
        _caption(theme, context.l10n.closingThisDoesNotCancelTheUpload),
      ],
    );
  }

  List<Widget> _content(ShadThemeData theme) {
    if (_targetChanged) {
      return [
        _line(context.l10n.theMachineChangedNothingWasPreparedOr),
        _caption(theme, context.l10n.closeThisAndOpenItAgainOn),
      ];
    }
    if (_targetUnknown) {
      return [
        _line(context.l10n.thisMachineHasNotReportedWhichMachine),
        _caption(theme, context.l10n.reconnectItThenOpenThisAgain),
      ];
    }
    final preview = _preview;
    final outcome = _outcome;
    if (outcome != null) return _outcomeDetails(theme, outcome, preview);
    if (_confirmUnknown) return _unknownOutcome(theme);
    return [
      if (preview == null) ..._readbackDetails(theme),
      if (preview == null) ...[
        ShadButton.outline(
          key: managedFirmwareCheckKey,
          size: ShadButtonSize.sm,
          onPressed: _busy ? null : _startCheck,
          child: Text(context.l10n.checkForFirmware),
        ),
        _caption(theme, context.l10n.checksForAReleaseWithoutDownloadingIt),
      ],
      if (_checking) _busyRow(context.l10n.checkingForPublishedFirmware),
      if (_checkFailed) _line(context.l10n.theFirmwareCheckCouldNotRun),
      ..._checkOutcome(theme),
      if (_preparing) _busyRow(context.l10n.downloadingAndCheckingTheFirmware),
      if (_prepareRefusal != null)
        _line(context.l10n.message(_prepareRefusal!)),
      if (preview != null) ..._previewDetails(theme, preview),
      if (preview != null && !_confirmSubmitted)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: ShadButton.ghost(
            key: managedFirmwareCancelPreviewKey,
            size: ShadButtonSize.sm,
            onPressed: _busy ? null : _cancelPreview,
            child: Text(context.l10n.cancelPreparation),
          ),
        ),
    ];
  }

  /// Read-only evidence the client observed about this machine, in its own
  /// words: the reported serial and build, the serial this screen is bound to
  /// when it disagrees, and a verified running identity once a post-restart
  /// readback matched one staged install.
  List<Widget> _readbackDetails(ShadThemeData theme) {
    final readback = _readbackSource?.readback;
    if (readback == null) return const [];
    final serial = readback.serial;
    final build = readback.installedBuild;
    final bound = readback.boundSerial;
    final verified = readback.verified;
    final note = readback.note;
    return [
      if (serial != null || build != null)
        _line(
          [
            if (serial != null) context.l10n.serialNumberValue(serial),
            if (build != null) context.l10n.installedBuildValue(build),
          ].join(' · '),
        ),
      if (serial != null && bound != null && serial != bound)
        _line(context.l10n.thisScreenIsBoundToSerialBut(bound, serial)),
      if (verified != null)
        _line(
          context.l10n.verifiedRunningBuildSource(
            verified.releaseTag,
            verified.build,
            verified.sourceCommit,
            verified.sourceClean
                ? context.l10n.wordClean
                : context.l10n.wordDirty,
            switch (verified.afterRestart) {
              true => context.l10n.afterARestart,
              false => context.l10n.afterAReconnect,
              null => context.l10n.inAnEarlierVerification,
            },
          ),
        ),
      if (note != null) _caption(theme, context.l10n.message(note)),
    ];
  }

  List<Widget> _checkOutcome(ShadThemeData theme) {
    final checked = _checked;
    if (checked == null || _preview != null || _outcome != null) {
      return const [];
    }
    switch (checked.status) {
      case FirmwareReleaseCheckStatus.available:
        final candidate = checked.candidate;
        if (candidate == null) {
          return [
            _line(context.l10n.theFirmwareSourceReturnedAnUnreadableAnswer),
          ];
        }
        return [
          _candidateTile(candidate),
          if (_selected != null) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ShadButton(
                key: managedFirmwarePrepareKey,
                size: ShadButtonSize.sm,
                onPressed: _busy ? null : _prepare,
                child: Text(context.l10n.prepareInstall),
              ),
            ),
            _caption(
              theme,
              context.l10n.downloadsAndVerifiesTheUpdateInstallationComes,
            ),
          ],
        ];
      case FirmwareReleaseCheckStatus.nonePublished:
        return [_line(context.l10n.noFirmwareIsPublishedForThisMachine)];
      case FirmwareReleaseCheckStatus.incomplete:
        return [_line(context.l10n.theCheckDidNotFinish)];
      case FirmwareReleaseCheckStatus.unavailable:
        return [_line(context.l10n.theFirmwareSourceIsUnavailable)];
      case FirmwareReleaseCheckStatus.failed:
        return [_line(context.l10n.theNewestPublishedReleaseCouldNotBe)];
    }
  }

  Widget _candidateTile(FirmwareReleaseCandidate candidate) {
    final selected = _selected != null;
    final build = candidate.descriptor.manifest.artifacts.first.build;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ShadButton.outline(
        key: managedFirmwareCandidateKey,
        size: ShadButtonSize.sm,
        leading: Icon(
          selected ? LucideIcons.checkCircle2 : LucideIcons.circle,
          size: 16,
        ),
        onPressed: _busy
            ? null
            : () => setState(() {
                _selected = candidate;
              }),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.release(candidate.releaseVersion)),
            Text(
              candidate.isPrerelease
                  ? context.l10n.firmwareBuildPrerelease(build)
                  : context.l10n.firmwareBuild(build),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _previewDetails(
    ShadThemeData theme,
    FirmwareOnlinePreview preview,
  ) {
    final installed = preview.installedBuild;
    final warnings = preview.warningCodes.map(
      (code) => context.l10n.message(_warningText(code)),
    );
    return [
      const Divider(height: 20),
      _line(
        context.l10n.build2(
          installed ?? context.l10n.unknownValue,
          preview.expectedBuild,
        ),
      ),
      _line(
        [
          preview.model,
          if (_boundTarget?.serial case final serial?)
            context.l10n.serialNumberValue(serial),
        ].join(' · '),
      ),
      _line(
        warnings.isEmpty
            ? context.l10n.warningsNoneReported
            : context.l10n.warnings(warnings.join(', ')),
      ),
      _caption(
        theme,
        context.l10n.previewValidUntil(_formatTime(preview.expiresAt)),
      ),
      if (warnings.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: ShadCheckbox(
            key: managedFirmwareAcknowledgeKey,
            value: _acknowledged,
            enabled: !_confirming,
            onChanged: (value) => setState(() {
              _acknowledged = value;
            }),
            label: Text(context.l10n.iUnderstandTheseWarningsAndWantTo),
          ),
        ),
      _caption(theme, context.l10n.restartTheMachineAfterTheTransferFinishes),
    ];
  }

  List<Widget> _outcomeDetails(
    ShadThemeData theme,
    FirmwareOnlineConfirmResult outcome,
    FirmwareOnlinePreview? preview,
  ) {
    switch (outcome.status) {
      case FirmwareOnlineConfirmStatus.refused:
        return [
          const Divider(height: 20),
          _line(context.l10n.couldNotStartTheInstall),
          _caption(theme, context.l10n.nothingWasWrittenToTheMachine),
        ];
      case FirmwareOnlineConfirmStatus.notStarted:
        return [
          const Divider(height: 20),
          _line(context.l10n.theTransferDidNotStart),
          _caption(theme, context.l10n.nothingWasWrittenToTheMachine),
        ];
      case FirmwareOnlineConfirmStatus.indeterminate:
        return _unknownOutcome(theme);
      case FirmwareOnlineConfirmStatus.staged:
        return [
          _line(context.l10n.firmwareStagedRestartTheMachineToFinish),
          if (preview != null)
            _line(context.l10n.stagedBuild(preview.expectedBuild)),
          _caption(
            theme,
            context.l10n.afterRestartingReconnectToCheckTheRunning,
          ),
        ];
    }
  }

  List<Widget> _unknownOutcome(ShadThemeData theme) => [
    _line(context.l10n.theInstallOutcomeIsUnknown),
    _caption(theme, context.l10n.firmwareMayHaveBeenErasedOrOnly),
  ];

  Widget _line(String text) =>
      Padding(padding: const EdgeInsets.only(top: 8), child: Text(text));

  Widget _caption(ShadThemeData theme, String text) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(text, style: theme.textTheme.muted),
  );

  Widget _busyRow(String label) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      children: [
        SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            key: managedFirmwareBusyKey,
            strokeWidth: 2,
            semanticsLabel: context.l10n.managedFirmwareInstallInProgress,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(label)),
      ],
    ),
  );

  String _formatTime(DateTime value) {
    final local = value.toLocal();
    String two(int part) => part.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }
}

String _warningText(String code) => switch (code) {
  bengleMs24BootloaderUnverifiedWarning =>
    'Decaid could not verify all compatibility requirements for this update. '
        'If you are unsure, contact Decent support before continuing.',
  FirmwareManagedWarningCode.reinstallSameBuild =>
    'This release is the build the machine already runs.',
  FirmwareManagedWarningCode.downswitchLowerBuild =>
    'This release is older than the build the machine runs.',
  FirmwareManagedWarningCode.installedBuildUnknown =>
    'Decaid could not read the installed build.',
  FirmwareManagedWarningCode.installedSourceReadbackUnknown =>
    'Decaid could not read the installed source revision.',
  FirmwareManagedWarningCode.durableIdentityUnknown =>
    'Decaid could not read the machine serial.',
  _ => 'Decaid could not verify compatibility.',
};

FirmwareOnlineCandidateIdentity _identityOf(
  FirmwareReleaseCandidate candidate,
) => FirmwareOnlineCandidateIdentity.fromJson(<String, Object?>{
  'repository': candidate.repository,
  'releaseId': candidate.releaseId,
  'releaseTag': candidate.releaseTag,
  'releaseVersion': candidate.releaseVersion.toString(),
  'machineFamily': candidate.family.wireName,
  'channel': candidate.channel.wireName,
  'isPrerelease': candidate.isPrerelease,
  'descriptorAssetId': candidate.descriptorAssetId,
  'descriptorByteLength': candidate.descriptorByteLength,
  'descriptorSha256': candidate.descriptorSha256,
  'archiveAssetId': candidate.archiveAssetId,
  'archiveByteLength': candidate.archiveByteLength,
  'archiveSha256': candidate.archiveSha256,
});
