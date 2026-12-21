import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/dial_instrument.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

class LiveBrewView extends StatelessWidget {
  final LiveMode mode;
  final String machineName;
  final String title;
  final BrewPhase phase;
  final double progress;
  final String valueLabel;
  final String elapsedLabel;
  final String goalLabel;
  final VoidCallback onStop;
  final VoidCallback? onSkip;

  const LiveBrewView({
    super.key,
    required this.mode,
    required this.machineName,
    required this.title,
    required this.phase,
    required this.progress,
    required this.valueLabel,
    required this.elapsedLabel,
    required this.goalLabel,
    required this.onStop,
    required this.onSkip,
  });

  bool get _isEspresso => mode == LiveMode.espresso;

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Stack(
      key: const Key('live-brew-view'),
      fit: StackFit.expand,
      children: [
        const DialBackdrop(),
        Positioned(
          left: 19,
          top: 19,
          child: DialInstrument.live(
            progress: progress,
            stageLabel: _isEspresso ? phase.label : mode.activeLabel,
            valueLabel: valueLabel,
            elapsedLabel: elapsedLabel,
            largeValue: _isEspresso,
            onStop: onStop,
          ),
        ),
        Positioned(
          left: 20,
          bottom: 16,
          width: 504,
          height: 58,
          child: GlassPane(
            borderRadius: BorderRadius.circular(29),
            child: Center(
              child: Text(
                goalLabel,
                key: const Key('live-goal'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.mark,
                  fontSize: 17,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
        const Positioned(
          left: 539,
          right: 14,
          top: 15,
          bottom: 15,
          child: GlassPane(child: SizedBox.expand()),
        ),
        Positioned(
          left: 558,
          right: 33,
          top: 28,
          bottom: 40,
          child: _LiveDetails(view: this),
        ),
      ],
    );
  }
}

class _LiveDetails extends StatelessWidget {
  final LiveBrewView view;

  const _LiveDetails({required this.view});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final story = view._isEspresso ? view.phase.story : view.mode.story;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${view.machineName}  /  ${view.mode.label}'.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.mark,
            fontSize: 14,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          view.title,
          key: const Key('live-title'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.foreground,
            fontSize: 35,
            height: 1.05,
            fontWeight: FontWeight.w600,
            letterSpacing: -1.15,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          story,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.muted, fontSize: 21, height: 1.3),
        ),
        if (view._isEspresso) ...[
          const SizedBox(height: 22),
          for (final phase in BrewPhase.values)
            _PhaseRow(phase: phase, current: view.phase),
          const SizedBox(height: 20),
          if (view.onSkip != null)
            DialPillButton(
              key: const Key('live-skip'),
              label: 'Skip step',
              icon: LucideIcons.skipForward,
              onPressed: view.onSkip,
            ),
        ],
      ],
    );
  }
}

class _PhaseRow extends StatelessWidget {
  final BrewPhase phase;
  final BrewPhase current;

  const _PhaseRow({required this.phase, required this.current});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final isCurrent = phase == current;
    final isPast = phase.index < current.index;
    final color = isCurrent
        ? theme.mark
        : (isPast ? theme.foreground : theme.muted);
    return SizedBox(
      height: 42,
      child: Row(
        key: Key('live-phase-${phase.name}'),
        children: [
          Container(
            width: isCurrent ? 14 : 10,
            height: isCurrent ? 14 : 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isCurrent || isPast ? color : Colors.transparent,
              border: Border.all(color: color, width: 2),
            ),
          ),
          const SizedBox(width: 16),
          Text(
            phase.label,
            style: TextStyle(
              color: color,
              fontSize: 20,
              fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class LiveSummary {
  final LiveMode mode;
  final String title;
  final bool stopped;
  final Duration duration;
  final String amountLabel;
  final String amountCaption;
  final double temperature;

  const LiveSummary({
    required this.mode,
    required this.title,
    required this.stopped,
    required this.duration,
    required this.amountLabel,
    required this.amountCaption,
    required this.temperature,
  });

  String get headline {
    if (stopped) return 'Stopped';
    return mode == LiveMode.espresso
        ? 'Enjoy your coffee'
        : '${mode.label} complete';
  }
}

class ShotSummaryView extends StatelessWidget {
  final LiveSummary summary;
  final VoidCallback onDone;
  final VoidCallback onPhotoFrame;
  final VoidCallback? onOpenHistory;

  const ShotSummaryView({
    super.key,
    required this.summary,
    required this.onDone,
    required this.onPhotoFrame,
    this.onOpenHistory,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final seconds = summary.duration.inMilliseconds / 1000;
    return DialPanelScaffold(
      key: const Key('shot-summary-view'),
      title: 'Decaid',
      onBack: onDone,
      trailing: DialRoundButton(
        icon: LucideIcons.check,
        tooltip: 'Done',
        size: 52,
        onPressed: onDone,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 18),
            DialCaption(summary.title),
            const SizedBox(height: 10),
            Text(
              summary.headline,
              key: const Key('summary-headline'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 44,
                fontWeight: FontWeight.w600,
                letterSpacing: -1.4,
              ),
            ),
            const SizedBox(height: 34),
            Row(
              children: [
                _Stat(
                  value: '${seconds.toStringAsFixed(1)} s',
                  caption: 'Duration',
                ),
                _Stat(
                  value: summary.amountLabel,
                  caption: summary.amountCaption,
                ),
                _Stat(
                  value: '${summary.temperature.round()}°C',
                  caption: 'Temperature',
                ),
              ],
            ),
            const Spacer(),
            Row(
              children: [
                DialPillButton(
                  key: const Key('summary-photo-frame'),
                  label: 'Photo frame',
                  icon: LucideIcons.image,
                  onPressed: onPhotoFrame,
                ),
                const SizedBox(width: 14),
                if (onOpenHistory != null) ...[
                  DialPillButton(
                    label: 'Shot history',
                    icon: LucideIcons.history,
                    onPressed: onOpenHistory,
                  ),
                  const SizedBox(width: 14),
                ],
                const Spacer(),
                DialPillButton(
                  key: const Key('summary-done'),
                  label: 'Done',
                  gradient: [theme.accent, theme.accent],
                  ink: theme.accentInk,
                  onPressed: onDone,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String value;
  final String caption;

  const _Stat({required this.value, required this.caption});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Expanded(
      child: Container(
        margin: const EdgeInsets.only(right: 14),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: theme.soft,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: theme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 30,
                fontWeight: FontWeight.w600,
                fontFeatures: tabularFigures,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.muted, fontSize: 15),
            ),
          ],
        ),
      ),
    );
  }
}
