import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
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
            label: Text(context.l10n.checkForFirmware),
          ),
          const SizedBox(height: 8),
          Text(
            context.l10n.looksUpThePublishedDe1StableFirmware,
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
                            semanticsLabel:
                                context.l10n.checkingForPublishedFirmware2,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.l10n.checkingForPublishedFirmware3,
                          ),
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
    if (_failed) return [_line(context.l10n.theFirmwareCheckCouldNotRun)];
    final result = _result;
    if (result == null) return const [];

    final lines = <Widget>[];
    switch (result.status) {
      case FirmwareReleaseCheckStatus.available:
        final candidate = result.candidate;
        if (candidate == null) {
          lines.add(
            _line(context.l10n.theFirmwareSourceReturnedAnUnreadableAnswer),
          );
          break;
        }
        lines
          ..add(_line(context.l10n.publishedRelease(candidate.releaseVersion)))
          ..add(
            _line(
              context.l10n.firmwareBuild(
                candidate.descriptor.manifest.artifact.build,
              ),
            ),
          )
          ..add(_caption(theme, context.l10n.thisCheckDoesNotTellYouWhat));
      case FirmwareReleaseCheckStatus.nonePublished:
        lines.add(_line(context.l10n.noFirmwarePublishedForDe1Stable));
      case FirmwareReleaseCheckStatus.incomplete:
        lines.add(_line(context.l10n.theCheckDidNotFinish));
      case FirmwareReleaseCheckStatus.unavailable:
        lines.add(_line(context.l10n.theFirmwareSourceIsUnavailable));
      case FirmwareReleaseCheckStatus.failed:
        lines.add(_line(context.l10n.theNewestPublishedReleaseCouldNotBe));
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
                  ? context.l10n.previouslyObservedNoFirmwarePublished
                  : context.l10n.previouslyObservedRelease(
                      identity.releaseVersion,
                    ),
            ),
          )
          ..add(
            _caption(
              theme,
              context.l10n.checked2(_formatObservedAt(stale.checkedAt)),
            ),
          )
          ..add(_caption(theme, context.l10n.thisEarlierResultIsNotCurrent));
      }
    }
    return lines;
  }

  String _formatObservedAt(DateTime value) {
    final utc = value.toUtc();
    String two(int part) => part.toString().padLeft(2, '0');
    return context.l10n.utc(
      utc.year,
      two(utc.month),
      two(utc.day),
      two(utc.hour),
      two(utc.minute),
    );
  }
}
