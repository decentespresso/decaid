import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/tablet_ui/dial_instrument.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/live/live_telemetry.dart';
import 'package:reaprime/src/tablet_ui/maintenance/maintenance_copy.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_widgets.dart';

class MaintenanceRunView extends StatelessWidget {
  final MaintenanceController maintenance;
  final MaintenanceRun run;
  final VoidCallback onDone;

  const MaintenanceRunView({
    super.key,
    required this.maintenance,
    required this.run,
    required this.onDone,
  });

  @override
  Widget build(BuildContext context) => switch (run.phase) {
    MaintenancePhase.running => _RunningView(
      key: const Key('maintenance-running'),
      maintenance: maintenance,
      run: run,
    ),
    MaintenancePhase.done ||
    MaintenancePhase.stopped ||
    MaintenancePhase.failed => _ResultView(
      key: const Key('maintenance-result'),
      maintenance: maintenance,
      run: run,
      onDone: onDone,
    ),
    _ => _WaitingView(
      key: const Key('maintenance-waiting'),
      maintenance: maintenance,
      run: run,
    ),
  };
}

class _RunningView extends StatefulWidget {
  final MaintenanceController maintenance;
  final MaintenanceRun run;

  const _RunningView({super.key, required this.maintenance, required this.run});

  @override
  State<_RunningView> createState() => _RunningViewState();
}

class _RunningViewState extends State<_RunningView> {
  final ValueNotifier<double> _progress = ValueNotifier(0);
  final ValueNotifier<LiveReadout> _readout = ValueNotifier(LiveReadout.empty);
  late final Timer _ticker;

  bool get _hasKnownLength =>
      widget.run.action == MaintenanceAction.backflush &&
      widget.run.flowStartedAt != null;

  @override
  void initState() {
    super.initState();
    _publish();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _publish());
  }

  @override
  void didUpdateWidget(_RunningView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _publish();
  }

  @override
  void dispose() {
    _ticker.cancel();
    _progress.dispose();
    _readout.dispose();
    super.dispose();
  }

  Duration _since(DateTime? moment) {
    if (moment == null) return Duration.zero;
    final elapsed = widget.maintenance.clock().difference(moment);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  double _fraction() {
    final total = widget.maintenance.backflushDuration.inMilliseconds;
    if (!_hasKnownLength || total <= 0) return 0;
    final elapsed = _since(widget.run.flowStartedAt).inMilliseconds;
    return (elapsed / total).clamp(0.0, 1.0);
  }

  void _publish() {
    final elapsed = _clockLabel(_since(widget.run.startedAt));
    final fraction = _fraction();
    _progress.value = fraction;
    _readout.value = LiveReadout(
      value: _hasKnownLength ? '${(fraction * 100).floor()}%' : elapsed,
      elapsed: _hasKnownLength ? elapsed : 'elapsed',
      pressure: '-',
      flow: '-',
      temperature: '-',
      weightFlow: '-',
    );
  }

  static String _clockLabel(Duration elapsed) =>
      '${elapsed.inMinutes}:'
      '${(elapsed.inSeconds % 60).toString().padLeft(2, '0')}';

  String? get _stepLabel {
    if (!_hasKnownLength) return null;
    final count = widget
        .maintenance
        .workflowController
        .currentWorkflow
        .profile
        .steps
        .length;
    if (count == 0) return null;
    return 'Step ${(widget.run.profileFrame + 1).clamp(1, count)} of $count';
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final copy = MaintenanceCopy.of(widget.run.action);
    final problem = widget.run.problem;
    return Stack(
      fit: StackFit.expand,
      children: [
        const DialBackdrop(),
        Positioned(
          left: 19,
          top: 19,
          child: DialInstrument.live(
            progress: _progress,
            readout: _readout,
            stageLabel: maintenanceStage(widget.run),
            largeValue: true,
            onStop: widget.maintenance.stop,
          ),
        ),
        Positioned(
          left: 539,
          right: 14,
          top: 15,
          bottom: 15,
          child: GlassPane(
            padding: const EdgeInsets.fromLTRB(19, 24, 19, 19),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const DialCaption('Maintenance'),
                const SizedBox(height: 8),
                Text(
                  copy.title,
                  key: const Key('maintenance-title'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: 28,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.8,
                  ),
                ),
                if (_stepLabel case final step?)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Text(
                      step,
                      key: const Key('maintenance-step-label'),
                      style: TextStyle(color: theme.mark, fontSize: 20),
                    ),
                  ),
                const SizedBox(height: 22),
                Text(
                  widget.run.action == MaintenanceAction.transport
                      ? pullTankText
                      : 'Stay near the machine. Hot water and steam can come '
                            'out while this runs.',
                  style: TextStyle(color: theme.foreground, fontSize: 19),
                ),
                if (problem != null) ...[
                  const SizedBox(height: 14),
                  SettingsNote(
                    maintenanceProblemText(problem),
                    key: const Key('maintenance-problem'),
                    warning: true,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MessageLayout extends StatelessWidget {
  final String title;
  final String headline;
  final String message;
  final IconData icon;
  final VoidCallback? onBack;
  final List<Widget> notes;
  final List<Widget> actions;

  const _MessageLayout({
    required this.title,
    required this.headline,
    required this.message,
    required this.icon,
    required this.onBack,
    required this.actions,
    this.notes = const [],
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return DialPanelScaffold(
      title: title,
      onBack: onBack,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 26),
          Icon(icon, size: 46, color: theme.mark),
          const SizedBox(height: 18),
          Text(
            headline,
            key: const Key('maintenance-headline'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.foreground,
              fontSize: 40,
              fontWeight: FontWeight.w600,
              letterSpacing: -1.2,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            message,
            key: const Key('maintenance-message'),
            style: TextStyle(color: theme.foreground, fontSize: 21),
          ),
          const SizedBox(height: 10),
          ...notes,
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              for (final action in actions) ...[
                const SizedBox(width: 14),
                action,
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _WaitingView extends StatelessWidget {
  final MaintenanceController maintenance;
  final MaintenanceRun run;

  const _WaitingView({super.key, required this.maintenance, required this.run});

  String get _message => switch (run.phase) {
    MaintenancePhase.loading =>
      'Sending the cleaning profile to the machine. Do not press the group '
          'head yet.',
    MaintenancePhase.requested when run.startsAtGroupHead => groupHeadText,
    MaintenancePhase.requested => 'Waiting for the machine to start.',
    MaintenancePhase.notStarted => notStartedText,
    MaintenancePhase.disconnected => connectionLostText,
    _ => 'Putting your recipe back.',
  };

  @override
  Widget build(BuildContext context) {
    final copy = MaintenanceCopy.of(run.action);
    final finishing = run.phase == MaintenancePhase.finishing;
    final disconnected = run.phase == MaintenancePhase.disconnected;
    return _MessageLayout(
      title: copy.title,
      headline: maintenanceStage(run),
      message: _message,
      icon: disconnected ? LucideIcons.bluetoothOff : copy.icon,
      onBack: finishing ? null : maintenance.stop,
      actions: [
        if (!finishing)
          DialPillButton(
            key: const Key('maintenance-cancel'),
            label: disconnected ? 'Close' : 'Cancel',
            onPressed: maintenance.stop,
          ),
      ],
    );
  }
}

class _ResultView extends StatelessWidget {
  final MaintenanceController maintenance;
  final MaintenanceRun run;
  final VoidCallback onDone;

  const _ResultView({
    super.key,
    required this.maintenance,
    required this.run,
    required this.onDone,
  });

  String _message(MaintenanceCopy copy) {
    final problem = run.problem;
    if (problem != null) return maintenanceProblemText(problem);
    if (run.phase == MaintenancePhase.done) return copy.afterwards;
    return run.hasStarted
        ? 'You stopped it before the end. Check the machine before the next '
              'coffee.'
        : 'Nothing was started.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final copy = MaintenanceCopy.of(run.action);
    return _MessageLayout(
      title: copy.title,
      headline: maintenanceStage(run),
      message: _message(copy),
      icon: switch (run.phase) {
        MaintenancePhase.done => LucideIcons.circleCheck,
        MaintenancePhase.failed => LucideIcons.triangleAlert,
        _ => LucideIcons.circleStop,
      },
      onBack: onDone,
      notes: [
        if (!run.recipeSent)
          const SettingsNote(
            'Your recipe did not reach the machine. Send it again before the '
            'next coffee.',
            key: Key('maintenance-recipe-warning'),
            warning: true,
          ),
      ],
      actions: [
        if (!run.recipeSent)
          DialPillButton(
            key: const Key('maintenance-resend'),
            label: 'Send recipe again',
            icon: LucideIcons.refreshCw,
            onPressed: maintenance.resendRecipe,
          ),
        DialPillButton(
          key: const Key('maintenance-done'),
          label: 'Done',
          gradient: [theme.accent, theme.accent],
          ink: theme.accentInk,
          onPressed: onDone,
        ),
      ],
    );
  }
}
