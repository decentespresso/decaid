import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/tank_gauge.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

class HomeStatusRow extends StatelessWidget {
  final String label;
  final MachineReadinessKind readiness;
  final bool connecting;
  final De1WaterLevels? waterLevels;
  final VoidCallback? onStatusTap;
  final VoidCallback onOpenTank;
  final VoidCallback onSleep;
  final VoidCallback onWake;
  final VoidCallback onOpenSettings;

  const HomeStatusRow({
    super.key,
    required this.label,
    required this.readiness,
    required this.connecting,
    required this.waterLevels,
    required this.onStatusTap,
    required this.onOpenTank,
    required this.onSleep,
    required this.onWake,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Row(
      children: [
        Expanded(
          child: InkWell(
            key: const Key('home-status-pill'),
            borderRadius: BorderRadius.circular(22),
            onTap: onStatusTap,
            child: SizedBox(
              height: 49,
              child: Row(
                children: [
                  StatusDot(color: _dotColor(theme)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      key: const Key('home-readiness'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.foreground,
                        fontSize: 18,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (readiness != MachineReadinessKind.disconnected)
          TankButton(
            key: const Key('home-tank'),
            levels: waterLevels,
            onPressed: onOpenTank,
          ),
        ..._powerControl(),
        DialRoundButton(
          key: const Key('home-settings'),
          icon: LucideIcons.settings2,
          tooltip: 'Settings',
          size: 48,
          onPressed: onOpenSettings,
        ),
      ],
    );
  }

  List<Widget> _powerControl() => switch (readiness) {
    MachineReadinessKind.sleeping => [
      DialRoundButton(
        key: const Key('home-wake'),
        icon: LucideIcons.sun,
        tooltip: 'Wake machine',
        size: 48,
        onPressed: onWake,
      ),
      const SizedBox(width: 6),
    ],
    MachineReadinessKind.ready ||
    MachineReadinessKind.warmingUp ||
    MachineReadinessKind.refillWater => [
      DialRoundButton(
        key: const Key('home-sleep'),
        icon: LucideIcons.moon,
        tooltip: 'Put machine to sleep',
        size: 48,
        onPressed: onSleep,
      ),
      const SizedBox(width: 6),
    ],
    _ => const [],
  };

  Color _dotColor(DialTheme theme) => switch (readiness) {
    MachineReadinessKind.disconnected when connecting => theme.accent,
    MachineReadinessKind.ready => theme.active,
    MachineReadinessKind.warmingUp => theme.accent,
    MachineReadinessKind.refillWater ||
    MachineReadinessKind.attention => theme.danger,
    _ => theme.muted,
  };
}
