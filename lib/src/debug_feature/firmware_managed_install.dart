import 'package:flutter/material.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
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
  });

  final FirmwareReleaseFamily family;
  final String model;
  final String sessionId;
}

final class FirmwareManagedInstallBinding {
  const FirmwareManagedInstallBinding({
    required this.machine,
    required this.client,
  });

  final De1Interface machine;
  final FirmwareManagedInstallClient client;
}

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

FirmwareManagedInstallClient? managedInstallClientFor(
  FirmwareManagedInstallBinding? binding,
  De1Interface machine,
) {
  if (binding == null || !identical(binding.machine, machine)) return null;
  final target = binding.client.target;
  if (target == null || target.family != FirmwareReleaseFamily.de1) return null;
  return binding.client;
}

class FirmwareManagedInstallDialog extends StatefulWidget {
  const FirmwareManagedInstallDialog({super.key, required this.client});

  final FirmwareManagedInstallClient client;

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
  bool _closed = false;
  final FirmwareUploadProgress _uploadProgress = FirmwareUploadProgress();

  bool get _busy => _checking || _preparing || _confirming;

  bool get _targetCurrent {
    final bound = _boundTarget;
    final current = widget.client.target;
    if (bound == null || current == null) return false;
    return current.family == bound.family &&
        current.model == bound.model &&
        current.sessionId == bound.sessionId;
  }

  @override
  void initState() {
    super.initState();
    _boundTarget = widget.client.target;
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
      if (!_targetCurrent) {
        _targetChanged = true;
        return;
      }
      _checked = checked;
    });
  }

  Future<void> _prepare() async {
    final candidate = _selected;
    if (candidate == null || _busy || _preview != null || _outcome != null) {
      return;
    }
    if (!_targetCurrent) {
      setState(() {
        _selected = null;
        _targetChanged = true;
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
    final targetMoved = !_targetCurrent;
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
    final targetMoved = !_targetCurrent;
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
      title: const Text('Install published firmware'),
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
    if (_boundTarget == null) {
      return [_line('This machine is not a supported managed install target.')];
    }
    if (_targetChanged) {
      return [
        _line('The machine changed. Nothing was prepared or installed on it.'),
        _caption(
          theme,
          'Close this and open it again on the machine you mean.',
        ),
      ];
    }
    final preview = _preview;
    final outcome = _outcome;
    return [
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
    final warnings = preview.warningCodes;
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
