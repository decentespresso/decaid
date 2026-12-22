import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/charts/shot_curves_chart.dart';
import 'package:reaprime/src/tablet_ui/dial_instrument.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/live/live_telemetry.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

const double _gap = 8;

class LiveBrewView extends StatelessWidget {
  final LiveMode mode;
  final String machineName;
  final String title;
  final BrewPhase phase;
  final String stageLabel;
  final LiveTelemetry telemetry;
  final bool hasScale;
  final String goalLabel;
  final VoidCallback onStop;
  final VoidCallback? onSkip;
  final VoidCallback? onExtend;

  const LiveBrewView({
    super.key,
    required this.mode,
    required this.machineName,
    required this.title,
    required this.phase,
    required this.stageLabel,
    required this.telemetry,
    required this.hasScale,
    required this.goalLabel,
    required this.onStop,
    this.onSkip,
    this.onExtend,
  });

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
            progress: telemetry.progress,
            readout: telemetry.readout,
            stageLabel: stageLabel,
            largeValue: mode == LiveMode.espresso,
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
            padding: const EdgeInsets.symmetric(horizontal: 24),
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
          top: 27,
          bottom: 27,
          child: _LiveDetails(view: this),
        ),
      ],
    );
  }
}

class _LiveDetails extends StatelessWidget {
  final LiveBrewView view;

  const _LiveDetails({required this.view});

  List<CurveStrip> get _strips => switch (view.mode) {
    LiveMode.espresso => espressoStrips(hasWeight: view.hasScale),
    LiveMode.steam => const [CurveStrip.pressureFlow, CurveStrip.temperature],
    LiveMode.hotWater => [
      CurveStrip.flow,
      if (view.hasScale) CurveStrip.weight,
    ],
    LiveMode.flush => const [CurveStrip.flow],
  };

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final action = _buildAction();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 54,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DialCaption(
                '${view.machineName}  /  ${view.mode.label}',
                maxLines: 1,
              ),
              const Spacer(),
              Text(
                view.title,
                key: const Key('live-title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 26,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.8,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: _gap),
        SizedBox(
          height: 28,
          child: view.mode == LiveMode.espresso
              ? _PhaseStepper(current: view.phase)
              : Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    view.mode.story,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.muted, fontSize: 17),
                  ),
                ),
        ),
        const SizedBox(height: _gap),
        SizedBox(height: 56, child: _LiveNumbers(view: view)),
        const SizedBox(height: _gap),
        Expanded(
          child: ShotCurvesChart(
            key: const Key('live-chart'),
            samples: view.telemetry.samples,
            strips: _strips,
            semanticsLabel: _chartSummary(),
          ),
        ),
        if (view.mode == LiveMode.espresso || view.mode == LiveMode.steam) ...[
          const SizedBox(height: _gap),
          SizedBox(
            height: 52,
            child: Align(alignment: Alignment.centerLeft, child: action),
          ),
        ],
      ],
    );
  }

  String _chartSummary() {
    final readout = view.telemetry.readout.value;
    return 'Live chart, ${view.stageLabel}. '
        'Pressure ${readout.pressure} bar, flow ${readout.flow} ml/s, '
        'temperature ${readout.temperature} degrees.';
  }

  Widget? _buildAction() {
    if (view.onSkip != null) {
      return DialPillButton(
        key: const Key('live-skip'),
        label: 'Skip step',
        icon: LucideIcons.skipForward,
        onPressed: view.onSkip,
      );
    }
    if (view.onExtend != null) {
      return DialPillButton(
        key: const Key('live-extend'),
        label: '10 s',
        icon: LucideIcons.plus,
        onPressed: view.onExtend,
      );
    }
    return null;
  }
}

class _PhaseStepper extends StatelessWidget {
  final BrewPhase current;

  const _PhaseStepper({required this.current});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    const phases = [BrewPhase.soaking, BrewPhase.pouring, BrewPhase.finishing];
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          for (final phase in phases) ...[
            if (phase != phases.first)
              Container(
                width: 34,
                height: 1,
                margin: const EdgeInsets.symmetric(horizontal: 9),
                color: theme.border,
              ),
            _PhaseStep(phase: phase, current: current),
          ],
        ],
      ),
    );
  }
}

class _PhaseStep extends StatelessWidget {
  final BrewPhase phase;
  final BrewPhase current;

  const _PhaseStep({required this.phase, required this.current});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final isCurrent = phase == current;
    final reached = phase.index <= current.index;
    final color = isCurrent
        ? theme.mark
        : (reached ? theme.foreground : theme.muted);
    return Row(
      key: Key('live-phase-${phase.name}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: reached ? color : null,
            border: Border.all(color: color, width: 2),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          phase.label,
          style: TextStyle(
            color: color,
            fontSize: 15,
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _LiveNumbers extends StatelessWidget {
  final LiveBrewView view;

  const _LiveNumbers({required this.view});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return RepaintBoundary(
      child: ValueListenableBuilder<LiveReadout>(
        valueListenable: view.telemetry.readout,
        builder: (context, readout, _) {
          final pressure = _LiveNumber(
            id: 'pressure',
            value: readout.pressure,
            unit: 'bar',
            color: theme.seriesPressure,
          );
          final flow = _LiveNumber(
            id: 'flow',
            value: readout.flow,
            unit: 'ml/s',
            color: theme.seriesFlow,
          );
          final temperature = _LiveNumber(
            id: 'temperature',
            value: readout.temperature,
            unit: '°C',
            color: theme.seriesTemperature,
          );
          final weightFlow = _LiveNumber(
            id: 'weight-flow',
            value: readout.weightFlow,
            unit: 'g/s',
            color: theme.seriesWeight,
          );
          return Row(
            children: switch (view.mode) {
              LiveMode.espresso => [
                pressure,
                flow,
                temperature,
                if (view.hasScale) weightFlow,
              ],
              LiveMode.steam => [temperature, pressure, flow],
              LiveMode.hotWater => [
                flow,
                temperature,
                if (view.hasScale) weightFlow,
              ],
              LiveMode.flush => [flow, temperature],
            },
          );
        },
      ),
    );
  }
}

class _LiveNumber extends StatelessWidget {
  final String id;
  final String value;
  final String unit;
  final Color color;

  const _LiveNumber({
    required this.id,
    required this.value,
    required this.unit,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            value,
            key: Key('live-$id'),
            maxLines: 1,
            style: TextStyle(
              color: theme.foreground,
              fontSize: 24,
              height: 1.15,
              fontWeight: FontWeight.w600,
              fontFeatures: tabularFigures,
            ),
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(unit, style: TextStyle(color: theme.muted, fontSize: 13)),
            ],
          ),
        ],
      ),
    );
  }
}
