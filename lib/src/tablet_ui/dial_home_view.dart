import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/connection_manager.dart'
    show ConnectionPhase;
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/services/weather/weather_models.dart';
import 'package:reaprime/src/tablet_ui/dial_instrument.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

const double defaultDialTargetYield = 36.0;

double displayedTargetYield(Workflow workflow) {
  final stored = workflow.context?.targetYield;
  return stored != null && stored > 0 ? stored : defaultDialTargetYield;
}

double workflowTemperature(Workflow workflow) {
  final steps = workflow.profile.steps;
  return steps.isEmpty ? 93 : steps.first.temperature;
}

class DialHomeView extends StatelessWidget {
  final Workflow workflow;
  final MachineReadiness readiness;
  final bool scaleConnected;
  final DateTime now;
  final WeatherSnapshot? weather;
  final domain.ShotRecord? lastShot;
  final String? notice;
  final ConnectionPhase? connectionPhase;
  final VoidCallback? onConnectTap;
  final ValueChanged<double> onTargetChanged;
  final VoidCallback onBrew;
  final VoidCallback onSteam;
  final VoidCallback onHotWater;
  final VoidCallback onFlush;
  final VoidCallback onOpenRecipes;
  final VoidCallback onOpenHistory;
  final VoidCallback onOpenWeather;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenPhotoFrame;

  const DialHomeView({
    super.key,
    required this.workflow,
    required this.readiness,
    required this.scaleConnected,
    required this.now,
    required this.weather,
    required this.lastShot,
    required this.onTargetChanged,
    required this.onBrew,
    required this.onSteam,
    required this.onHotWater,
    required this.onFlush,
    required this.onOpenRecipes,
    required this.onOpenHistory,
    required this.onOpenWeather,
    required this.onOpenSettings,
    required this.onOpenPhotoFrame,
    this.notice,
    this.connectionPhase,
    this.onConnectTap,
  });

  bool get _disconnected => readiness.kind == MachineReadinessKind.disconnected;

  bool get _connectionBusy => switch (connectionPhase) {
    ConnectionPhase.scanning ||
    ConnectionPhase.connectingMachine ||
    ConnectionPhase.connectingScale => true,
    _ => false,
  };

  String get statusLabel {
    if (!_disconnected) return readiness.label;
    return switch (connectionPhase) {
      ConnectionPhase.scanning => 'Scanning…',
      ConnectionPhase.connectingMachine ||
      ConnectionPhase.connectingScale => 'Connecting…',
      _ when onConnectTap != null => 'Offline · Tap to connect',
      _ => readiness.label,
    };
  }

  VoidCallback? get statusTap =>
      _disconnected && !_connectionBusy ? onConnectTap : null;

  double get _targetYield => displayedTargetYield(workflow);

  double get _dose => workflow.context?.targetDoseWeight ?? 18;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DialBackdrop(),
        Positioned(
          left: 19,
          top: 19,
          child: DialInstrument.idle(
            targetYield: _targetYield,
            dose: _dose,
            onTargetChanged: onTargetChanged,
            onBrew: onBrew,
          ),
        ),
        Positioned(
          left: 20,
          bottom: 16,
          width: 504,
          height: 58,
          child: _FooterStrip(
            now: now,
            weather: weather,
            onOpenPhotoFrame: onOpenPhotoFrame,
            onOpenWeather: onOpenWeather,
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
          bottom: 26,
          child: _RightBay(home: this),
        ),
        if (notice != null)
          Positioned(
            top: 10,
            left: 40,
            width: 466,
            child: _NoticeBanner(text: notice!),
          ),
      ],
    );
  }
}

class _FooterStrip extends StatelessWidget {
  final DateTime now;
  final WeatherSnapshot? weather;
  final VoidCallback onOpenPhotoFrame;
  final VoidCallback onOpenWeather;

  const _FooterStrip({
    required this.now,
    required this.weather,
    required this.onOpenPhotoFrame,
    required this.onOpenWeather,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final snapshot = weather;
    return GlassPane(
      borderRadius: BorderRadius.circular(29),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          _StripButton(
            key: const Key('home-clock'),
            onTap: onOpenPhotoFrame,
            child: Text(
              formatClockWithMeridiem(now, use24Hour: use24HourClock(context)),
              style: TextStyle(
                color: theme.foreground,
                fontSize: 18,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.4,
                fontFeatures: tabularFigures,
              ),
            ),
          ),
          Container(width: 1, height: 20, color: theme.border),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _StripButton(
                key: const Key('home-weather'),
                onTap: onOpenWeather,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      snapshot == null
                          ? LucideIcons.cloudSun
                          : weatherIconData(snapshot.condition.icon),
                      size: 22,
                      color: theme.mark,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        snapshot == null
                            ? 'Weather'
                            : '${formatTemperature(snapshot.temperature)}  ${snapshot.conditionLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.foreground,
                          fontSize: 17,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          DialRoundButton(
            key: const Key('home-photo-frame'),
            icon: LucideIcons.image,
            tooltip: 'Photo frame',
            size: 44,
            iconSize: 20,
            onPressed: onOpenPhotoFrame,
          ),
        ],
      ),
    );
  }
}

class _StripButton extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;

  const _StripButton({super.key, required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        height: 50,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        child: child,
      ),
    );
  }
}

class _RightBay extends StatelessWidget {
  final DialHomeView home;

  const _RightBay({required this.home});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final workflow = home.workflow;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: const Key('home-status-pill'),
                  borderRadius: BorderRadius.circular(22),
                  onTap: home.statusTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        StatusDot(color: _statusColor(theme)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            home.statusLabel,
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
              DialRoundButton(
                key: const Key('home-settings'),
                icon: LucideIcons.settings2,
                tooltip: 'Settings',
                onPressed: home.onOpenSettings,
              ),
            ],
          ),
          const SizedBox(height: 10),
          _RecipeCard(
            workflow: workflow,
            scaleConnected: home.scaleConnected,
            onTap: home.onOpenRecipes,
          ),
          const SizedBox(height: 8),
          _BayAction(
            key: const Key('home-steam'),
            icon: LucideIcons.waves,
            label: 'Steam',
            detail:
                '${workflow.steamSettings.duration} s · ${workflow.steamSettings.targetTemperature}°C',
            onTap: home.onSteam,
          ),
          _BayAction(
            key: const Key('home-hot-water'),
            icon: LucideIcons.droplet,
            label: 'Hot Water',
            detail:
                '${workflow.hotWaterData.volume} ml · ${workflow.hotWaterData.targetTemperature}°C',
            onTap: home.onHotWater,
          ),
          _BayAction(
            key: const Key('home-flush'),
            icon: LucideIcons.showerHead,
            label: 'Flush',
            detail: '${workflow.rinseData.duration} s',
            onTap: home.onFlush,
          ),
          Expanded(
            child: _LastShotFooter(
              shot: home.lastShot,
              now: home.now,
              onTap: home.onOpenHistory,
            ),
          ),
        ],
      ),
    );
  }

  Color _statusColor(DialTheme theme) => switch (home.readiness.kind) {
    MachineReadinessKind.disconnected when home._connectionBusy => theme.accent,
    MachineReadinessKind.ready => theme.active,
    MachineReadinessKind.warmingUp => theme.accent,
    MachineReadinessKind.refillWater ||
    MachineReadinessKind.attention => theme.danger,
    _ => theme.muted,
  };
}

class _RecipeCard extends StatelessWidget {
  final Workflow workflow;
  final bool scaleConnected;
  final VoidCallback onTap;

  const _RecipeCard({
    required this.workflow,
    required this.scaleConnected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final context_ = workflow.context;
    final dose = formatGrams(context_?.targetDoseWeight ?? 18);
    final target = formatGrams(displayedTargetYield(workflow));
    final temperature = workflowTemperature(workflow).round();
    return InkWell(
      key: const Key('home-recipe'),
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ESPRESSO',
              style: TextStyle(
                color: theme.mark,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    workflow.profile.title,
                    key: const Key('home-recipe-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.foreground,
                      fontSize: workflow.profile.title.length > 14 ? 31 : 36,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -1.5,
                    ),
                  ),
                ),
                Icon(LucideIcons.chevronRight, size: 25, color: theme.muted),
              ],
            ),
            Text(
              '$dose g → $target g · $temperature°C',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.muted,
                fontSize: 17,
                letterSpacing: -0.35,
                fontFeatures: tabularFigures,
              ),
            ),
            Text(
              scaleConnected
                  ? 'Auto-stop by weight'
                  : 'Timed stop · scale offline',
              key: const Key('home-stop-mode'),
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

class _BayAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final String detail;
  final VoidCallback onTap;

  const _BayAction({
    super.key,
    required this.icon,
    required this.label,
    required this.detail,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        height: 70,
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: theme.border)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            Icon(icon, size: 28, color: theme.mark),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 22,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.5,
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: theme.muted,
                  fontSize: 16,
                  fontFeatures: tabularFigures,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Icon(LucideIcons.chevronRight, size: 19, color: theme.foreground),
          ],
        ),
      ),
    );
  }
}

class _LastShotFooter extends StatelessWidget {
  final domain.ShotRecord? shot;
  final DateTime now;
  final VoidCallback onTap;

  const _LastShotFooter({
    required this.shot,
    required this.now,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final record = shot;
    final detail = record == null
        ? 'No shots yet · browse history'
        : _describe(record, use24HourClock(context));
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.border)),
      ),
      padding: const EdgeInsets.only(top: 10),
      alignment: Alignment.topLeft,
      child: InkWell(
        key: const Key('home-last-shot'),
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Row(
            children: [
              Icon(LucideIcons.history, size: 26, color: theme.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Last shot',
                      style: TextStyle(
                        color: theme.foreground,
                        fontSize: 17,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: theme.muted, fontSize: 15),
                    ),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 19, color: theme.muted),
            ],
          ),
        ),
      ),
    );
  }

  String _describe(domain.ShotRecord record, bool use24Hour) {
    final yieldGrams = record.annotations?.actualYield;
    final parts = [
      record.workflow.profile.title,
      formatRelativeDay(record.timestamp, now, use24Hour: use24Hour),
      if (yieldGrams != null && yieldGrams > 0) '${formatGrams(yieldGrams)} g',
    ];
    return parts.join(' · ');
  }
}

class _NoticeBanner extends StatelessWidget {
  final String text;

  const _NoticeBanner({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Center(
      child: Container(
        key: const Key('dial-notice'),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: theme.isDark
              ? const Color(0xE6141820)
              : const Color(0xF2FFFFFF),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: theme.border),
        ),
        child: Text(
          text,
          maxLines: 2,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.foreground,
            fontSize: 16,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
