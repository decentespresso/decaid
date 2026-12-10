import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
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
        _prepareRefusal = 'The install could not be prepared.';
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
        _prepareRefusal =
            'The install was not prepared (${prepared.reason ?? 'unknown'}).';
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
        _prepareRefusal =
            'No install was started. The prepared release did not match this '
            'machine.';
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
        widget.isBeta
            ? 'Install published beta firmware'
            : 'Install published firmware',
      ),
      description: const Text(
        'Installs a published release on this machine only. The file picker '
        'stays a separate local recovery action.',
      ),
      actions: [
        ShadButton.outline(
          key: managedFirmwareCloseKey,
          onPressed: _close,
          child: const Text('Close'),
        ),
        if (preview != null && !_confirmSubmitted)
          ShadButton(
            key: managedFirmwareConfirmKey,
            onPressed: installable ? _confirm : null,
            child: const Text('Install now'),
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
            'Release ${preview.candidate.releaseVersion} · build '
            '${preview.expectedBuild} · ${preview.model} '
            '(${preview.family.wireName})',
          ),
        _caption(theme, 'Closing this does not cancel the upload.'),
      ],
    );
  }

  List<Widget> _content(ShadThemeData theme) {
    if (_targetChanged) {
      return [
        _line('The machine changed. Nothing was prepared or installed on it.'),
        _caption(
          theme,
          'Close this and open it again on the machine you mean.',
        ),
      ];
    }
    if (_targetUnknown) {
      return [
        _line(
          'This machine has not reported which machine it is yet. Nothing was '
          'prepared or installed on it.',
        ),
        _caption(theme, 'Reconnect it, then open this again.'),
      ];
    }
    final preview = _preview;
    final outcome = _outcome;
    return [
      ..._readbackDetails(theme),
      if (preview == null && outcome == null) ...[
        ShadButton.outline(
          key: managedFirmwareCheckKey,
          size: ShadButtonSize.sm,
          onPressed: _busy ? null : _startCheck,
          child: const Text('Check for firmware'),
        ),
        _caption(
          theme,
          'Reads published metadata only. This check downloads, prepares and '
          'installs nothing.',
        ),
      ],
      if (_checking) _busyRow('Checking for published firmware…'),
      if (_checkFailed) _line('The firmware check could not run.'),
      ..._checkOutcome(theme),
      if (_preparing) _busyRow('Preparing the exact release…'),
      if (_prepareRefusal != null) _line(_prepareRefusal!),
      if (preview != null) ..._previewDetails(theme, preview),
      if (outcome != null) ..._outcomeDetails(theme, outcome, preview),
      if (_confirmUnknown) ..._unknownOutcome(theme, null),
      if (preview != null && !_confirmSubmitted)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: ShadButton.ghost(
            key: managedFirmwareCancelPreviewKey,
            size: ShadButtonSize.sm,
            onPressed: _busy ? null : _cancelPreview,
            child: const Text('Discard this preview'),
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
            if (serial != null) 'Serial $serial',
            if (build != null) 'installed build $build',
          ].join(' · '),
        ),
      if (serial != null && bound != null && serial != bound)
        _line(
          'This screen is bound to serial $bound, but the machine reports '
          'serial $serial.',
        ),
      if (verified != null)
        _line(
          'Verified running: ${verified.releaseTag} · build '
          '${verified.build} · source ${verified.sourceCommit} '
          '(${verified.sourceClean ? 'clean' : 'dirty'}) '
          '${switch (verified.afterRestart) {
            true => 'after a restart.',
            false => 'after a reconnect.',
            null => 'in an earlier verification.',
          }}',
        ),
      if (note != null) _caption(theme, note),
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
          return [_line('The firmware source returned an unreadable answer.')];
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
                child: const Text('Prepare install'),
              ),
            ),
            _caption(
              theme,
              'Prepare downloads and verifies exactly this release. It does '
              'not install it.',
            ),
          ],
        ];
      case FirmwareReleaseCheckStatus.nonePublished:
        return [_line('No firmware is published for this machine.')];
      case FirmwareReleaseCheckStatus.incomplete:
        return [_line('The check did not finish.')];
      case FirmwareReleaseCheckStatus.unavailable:
        return [_line('The firmware source is unavailable.')];
      case FirmwareReleaseCheckStatus.failed:
        return [_line('The newest published release could not be read.')];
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
            Text('Release ${candidate.releaseVersion}'),
            Text(
              candidate.isPrerelease
                  ? 'Firmware build $build · prerelease'
                  : 'Firmware build $build',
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
    final warnings = preview.warningCodes.map(_warningText);
    return [
      const Divider(height: 20),
      _line(
        'Release ${preview.candidate.releaseVersion} · '
        '${preview.candidate.releaseTag}',
      ),
      _line('Installed build: ${installed ?? 'not reported'}'),
      _line('Proposed build: ${preview.expectedBuild}'),
      _line('Target: ${preview.model} (${preview.family.wireName})'),
      _line(
        warnings.isEmpty
            ? 'Warnings: none reported'
            : 'Warnings: ${warnings.join(', ')}',
      ),
      _caption(theme, 'Preview valid until ${_formatTime(preview.expiresAt)}.'),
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
            label: const Text(
              'I understand these warnings and want to install this release.',
            ),
          ),
        ),
      _caption(
        theme,
        'Installing is one explicit action. The machine has to restart '
        'afterwards, and this screen does not report the firmware that runs.',
      ),
    ];
  }

  List<Widget> _outcomeDetails(
    ShadThemeData theme,
    FirmwareOnlineConfirmResult outcome,
    FirmwareOnlinePreview? preview,
  ) {
    final reason = outcome.reason;
    final suffix = reason == null ? '' : ' ($reason)';
    switch (outcome.status) {
      case FirmwareOnlineConfirmStatus.refused:
        return [
          const Divider(height: 20),
          _line('The install was refused$suffix.'),
          _caption(theme, 'Nothing was written to the machine.'),
        ];
      case FirmwareOnlineConfirmStatus.notStarted:
        return [
          const Divider(height: 20),
          _line('The transfer did not start$suffix.'),
          _caption(theme, 'Nothing was written to the machine.'),
        ];
      case FirmwareOnlineConfirmStatus.indeterminate:
        return _unknownOutcome(theme, reason);
      case FirmwareOnlineConfirmStatus.staged:
        final sameBuild =
            preview != null && preview.installedBuild == preview.expectedBuild;
        return [
          const Divider(height: 20),
          _line('Firmware staged. Restart the machine to finish.'),
          _caption(
            theme,
            sameBuild
                ? 'This staged the build the machine already reported. Restart '
                      'still applies, and this screen does not verify the '
                      'firmware that runs.'
                : 'The new firmware is not running yet, and this screen does '
                      'not check whether it is.',
          ),
        ];
    }
  }

  List<Widget> _unknownOutcome(ShadThemeData theme, String? reason) {
    final suffix = reason == null ? '' : ' ($reason)';
    return [
      const Divider(height: 20),
      _line('The install outcome is unknown$suffix.'),
      _caption(
        theme,
        'This is not a cancellation and not a safe-to-retry answer. Nothing '
        'was retried, and the machine may already have been erased.',
      ),
    ];
  }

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
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            key: managedFirmwareBusyKey,
            strokeWidth: 2,
            semanticsLabel: 'Managed firmware install in progress',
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
    'This update requires an MS24 bootloader. Decaid cannot check it.',
  FirmwareManagedWarningCode.reinstallSameBuild =>
    'This release is the build the machine already runs.',
  FirmwareManagedWarningCode.downswitchLowerBuild =>
    'This release is older than the build the machine runs.',
  _ => code,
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
