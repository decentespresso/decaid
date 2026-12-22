import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/charts/shot_curves_chart.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart';

class LiveSummary {
  final LiveMode mode;
  final String title;
  final bool stopped;
  final Duration duration;
  final String amountLabel;
  final double? amount;
  final String amountCaption;
  final double temperature;

  const LiveSummary({
    required this.mode,
    required this.title,
    required this.stopped,
    required this.duration,
    required this.amountLabel,
    this.amount,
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
  final ValueChanged<String>? onCompare;
  final ShotReviewSession? review;
  final CurveSamples? samples;
  final ValueChanged<String>? onUseGrind;

  const ShotSummaryView({
    super.key,
    required this.summary,
    required this.onDone,
    required this.onPhotoFrame,
    this.onOpenHistory,
    this.onCompare,
    this.review,
    this.samples,
    this.onUseGrind,
  });

  @override
  Widget build(BuildContext context) {
    final session = review;
    final curves = samples;
    if (session != null && curves != null) {
      return _ReviewedSummary(view: this, session: session, samples: curves);
    }
    final theme = DialThemeScope.of(context);
    final seconds = summary.duration.inMilliseconds / 1000;
    return DialPanelScaffold(
      key: const Key('shot-summary-view'),
      title: 'Decaid',
      onBack: onDone,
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

class _ReviewedSummary extends StatefulWidget {
  final ShotSummaryView view;
  final ShotReviewSession session;
  final CurveSamples samples;

  const _ReviewedSummary({
    required this.view,
    required this.session,
    required this.samples,
  });

  @override
  State<_ReviewedSummary> createState() => _ReviewedSummaryState();
}

class _ReviewedSummaryState extends State<_ReviewedSummary> {
  ReviewTextField? _editing;

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final view = widget.view;
    final editing = _editing;
    if (editing != null) {
      return ReviewTextEditor(
        field: editing,
        session: widget.session,
        onClose: () => setState(() => _editing = null),
      );
    }
    return DialPanelScaffold(
      key: const Key('shot-summary-view'),
      title: view.summary.headline,
      titleKey: const Key('summary-headline'),
      onBack: view.onDone,
      trailing: DialPillButton(
        key: const Key('summary-done'),
        label: 'Done',
        gradient: [theme.accent, theme.accent],
        ink: theme.accentInk,
        onPressed: view.onDone,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _buildShot()),
          const SizedBox(width: 26),
          SizedBox(
            width: shotReviewPanelWidth,
            child: ShotReviewPanel(
              session: widget.session,
              onEditText: (field) => setState(() => _editing = field),
              onUseGrind: view.onUseGrind,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShot() {
    final view = widget.view;
    final summary = view.summary;
    final seconds = summary.duration.inMilliseconds / 1000;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialCaption(summary.title, maxLines: 1),
        const SizedBox(height: 10),
        ListenableBuilder(
          listenable: widget.session,
          builder: (context, _) {
            final yielded =
                widget.session.record?.annotations?.actualYield ??
                summary.amount;
            final dose = widget.session.dose;
            return Row(
              children: [
                ShotFigure(
                  label: 'Time',
                  value: '${seconds.toStringAsFixed(1)} s',
                ),
                ShotFigure(
                  label: 'In cup',
                  value: yielded == null
                      ? '-'
                      : '${yielded.toStringAsFixed(1)} g',
                ),
                ShotFigure(
                  label: 'Ratio',
                  value: yielded == null || dose == null || dose <= 0
                      ? '-'
                      : '1 : ${(yielded / dose).toStringAsFixed(1)}',
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ShotCurvesChart(
            key: const Key('summary-chart'),
            samples: widget.samples,
            strips: espressoStrips(hasWeight: widget.samples.hasWeight),
            semanticsLabel:
                'Shot chart, ${seconds.toStringAsFixed(1)} seconds long',
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            DialRoundButton(
              key: const Key('summary-photo-frame'),
              icon: LucideIcons.image,
              tooltip: 'Photo frame',
              size: 52,
              onPressed: view.onPhotoFrame,
            ),
            if (view.onCompare != null)
              ListenableBuilder(
                listenable: widget.session,
                builder: (context, _) => widget.session.record == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: DialPillButton(
                          key: const Key('summary-compare'),
                          label: 'Compare',
                          fontSize: 17,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          onPressed: () =>
                              view.onCompare!(widget.session.shotId),
                        ),
                      ),
              ),
            if (view.onOpenHistory != null) ...[
              const SizedBox(width: 12),
              DialPillButton(
                key: const Key('summary-history'),
                label: 'History',
                fontSize: 17,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                onPressed: view.onOpenHistory,
              ),
            ],
          ],
        ),
      ],
    );
  }
}
