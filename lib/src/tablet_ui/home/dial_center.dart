import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/models/device/start_policy.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

enum DialCenterKind { brew, wake, plaque, hidden }

@immutable
class DialCenterState {
  final DialCenterKind kind;
  final String title;
  final String? detail;

  const DialCenterState._(this.kind, [this.title = '', this.detail]);

  const DialCenterState.plaque(String title, [String? detail])
    : this._(DialCenterKind.plaque, title, detail);

  static const brew = DialCenterState._(DialCenterKind.brew);
  static const wake = DialCenterState._(DialCenterKind.wake);
  static const hidden = DialCenterState._(DialCenterKind.hidden);

  static DialCenterState resolve(
    StartPolicy policy,
    MachineReadiness readiness,
  ) => switch (readiness.kind) {
    MachineReadinessKind.disconnected => const DialCenterState.plaque(
      'Machine offline',
    ),
    MachineReadinessKind.refillWater => const DialCenterState.plaque(
      'Add water',
    ),
    MachineReadinessKind.warmingUp => DialCenterState.plaque(
      'Warming up',
      readiness.warmUpDetail,
    ),
    MachineReadinessKind.sleeping =>
      policy == StartPolicy.unknown ? hidden : wake,
    _ when policy == StartPolicy.unknown => const DialCenterState.plaque(
      'Checking machine',
    ),
    MachineReadinessKind.ready =>
      policy == StartPolicy.tablet
          ? brew
          : const DialCenterState.plaque('Ready', 'Press the group head'),
    MachineReadinessKind.busy ||
    MachineReadinessKind.attention => DialCenterState.plaque(readiness.label),
  };
}

class DialCenterControl extends StatelessWidget {
  final DialCenterState state;
  final VoidCallback onBrew;
  final VoidCallback onWake;

  const DialCenterControl({
    super.key,
    required this.state,
    required this.onBrew,
    required this.onWake,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return switch (state.kind) {
      DialCenterKind.brew => DialPillButton(
        key: const Key('dial-brew'),
        label: 'Brew',
        icon: LucideIcons.coffee,
        height: 66,
        fontSize: 22,
        gradient: theme.brewGradient,
        ink: theme.brewInk,
        onPressed: onBrew,
      ),
      DialCenterKind.wake => DialPillButton(
        key: const Key('dial-wake'),
        label: 'Wake',
        icon: LucideIcons.sun,
        height: 66,
        fontSize: 22,
        gradient: theme.brewGradient,
        ink: theme.brewInk,
        onPressed: onWake,
      ),
      DialCenterKind.plaque => _Plaque(
        title: state.title,
        detail: state.detail,
      ),
      DialCenterKind.hidden => const SizedBox.shrink(),
    };
  }
}

class _Plaque extends StatelessWidget {
  final String title;
  final String? detail;

  const _Plaque({required this.title, required this.detail});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return IgnorePointer(
      child: Container(
        key: const Key('dial-plaque'),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: theme.soft,
          borderRadius: BorderRadius.circular(33),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              key: const Key('dial-plaque-title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 20,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.3,
              ),
            ),
            if (detail != null)
              Text(
                detail!,
                key: const Key('dial-plaque-detail'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.muted,
                  fontSize: 15,
                  fontFeatures: tabularFigures,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
