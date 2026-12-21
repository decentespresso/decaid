import 'package:flutter/material.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

typedef FirmwareReleaseCheckRequest = Future<FirmwareReleaseCheck> Function();

const _buttonKey = Key('advanced-firmware-check');
const _pendingKey = Key('advanced-firmware-check-pending');

class FirmwareReleaseCheckSection extends StatefulWidget {
  const FirmwareReleaseCheckSection({super.key, required this.check});

  final FirmwareReleaseCheckRequest check;

  @override
  State<FirmwareReleaseCheckSection> createState() =>
      _FirmwareReleaseCheckSectionState();
}

class _FirmwareReleaseCheckSectionState
    extends State<FirmwareReleaseCheckSection> {
  bool _pending = false;
  bool _failed = false;
  FirmwareReleaseCheck? _result;

  Future<void> _start() async {
    if (_pending) return;
    setState(() {
      _pending = true;
      _failed = false;
      _result = null;
    });
    final FirmwareReleaseCheck? result;
    try {
      result = await widget.check();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pending = false;
        _failed = true;
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _pending = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OutlinedButton.icon(
            key: _buttonKey,
            onPressed: _pending ? null : _start,
            icon: const Icon(Icons.manage_search, size: 18),
            label: const Text('Check for firmware'),
          ),
          const SizedBox(height: 8),
          Text(
            'Looks up the published DE1 stable firmware release. It does not '
            'read your machine and it cannot install firmware.',
            style: theme.textTheme.bodySmall,
          ),
          Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_pending)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            key: _pendingKey,
                            strokeWidth: 2,
                            semanticsLabel: 'Checking for published firmware',
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text('Checking for published firmware...'),
                        ),
                      ],
                    ),
                  ),
                ..._outcome(theme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _line(String text) =>
      Padding(padding: const EdgeInsets.only(top: 8), child: Text(text));

  Widget _caption(ThemeData theme, String text) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(text, style: theme.textTheme.bodySmall),
  );

  List<Widget> _outcome(ThemeData theme) {
    if (_failed) return [_line('The firmware check could not run.')];
    final result = _result;
    if (result == null) return const [];

    final lines = <Widget>[];
    switch (result.status) {
      case FirmwareReleaseCheckStatus.available:
        final candidate = result.candidate;
        if (candidate == null) {
          lines.add(
            _line('The firmware source returned an unreadable answer.'),
          );
          break;
        }
        lines
          ..add(_line('Published release ${candidate.releaseVersion}'))
          ..add(
            _line(
              'Firmware build ${candidate.descriptor.manifest.artifact.build}',
            ),
          )
          ..add(
            _caption(
              theme,
              'This check does not tell you what firmware is installed on '
              'your machine.',
            ),
          );
      case FirmwareReleaseCheckStatus.nonePublished:
        lines.add(_line('No firmware published for DE1 stable.'));
      case FirmwareReleaseCheckStatus.incomplete:
        lines.add(_line('The check did not finish.'));
      case FirmwareReleaseCheckStatus.unavailable:
        lines.add(_line('The firmware source is unavailable.'));
      case FirmwareReleaseCheckStatus.failed:
        lines.add(_line('The newest published release could not be read.'));
    }

    if (!result.isComplete) {
      final issue = result.issue;
      if (issue != null) lines.add(_caption(theme, issue.code));
      final stale = result.lastKnown;
      if (stale != null) {
        final identity = stale.identity;
        lines
          ..add(
            _line(
              identity == null
                  ? 'Previously observed: no firmware published'
                  : 'Previously observed: release ${identity.releaseVersion}',
            ),
          )
          ..add(
            _caption(theme, 'Checked ${_formatObservedAt(stale.checkedAt)}'),
          )
          ..add(_caption(theme, 'This earlier result is not current.'));
      }
    }
    return lines;
  }

  String _formatObservedAt(DateTime value) {
    final utc = value.toUtc();
    String two(int part) => part.toString().padLeft(2, '0');
    return '${utc.year}-${two(utc.month)}-${two(utc.day)} '
        '${two(utc.hour)}:${two(utc.minute)} UTC';
  }
}
