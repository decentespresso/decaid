import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class BatteryChargingSettingsPage extends StatefulWidget {
  const BatteryChargingSettingsPage({super.key, required this.controller});

  final SettingsController controller;

  @override
  State<BatteryChargingSettingsPage> createState() =>
      _BatteryChargingSettingsPageState();
}

class _BatteryChargingSettingsPageState
    extends State<BatteryChargingSettingsPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.batteryAndCharging)),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  _buildChargingModeSection(),
                  _buildNightModeSection(),
                  _buildEmergencyFloorSection(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildChargingModeSection() {
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.chargingMode,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(
            context.l10n.smartChargingManagesTheBatteryLevelTo,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 16),
          DropdownButton<ChargingMode>(
            isExpanded: true,
            value: widget.controller.chargingMode,
            onChanged: (mode) {
              if (mode != null) {
                widget.controller.setChargingMode(mode);
              }
            },
            items: [
              DropdownMenuItem(
                value: ChargingMode.disabled,
                child: Text(context.l10n.chargingAlways),
              ),
              DropdownMenuItem(
                value: ChargingMode.longevity,
                child: Text(context.l10n.maximizeBatteryLifespan4555),
              ),
              DropdownMenuItem(
                value: ChargingMode.balanced,
                child: Text(context.l10n.balanced4080),
              ),
              DropdownMenuItem(
                value: ChargingMode.highAvailability,
                child: Text(context.l10n.alwaysReady8095),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _chargingModeDescription(widget.controller.chargingMode),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNightModeSection() {
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShadSwitch(
            value: widget.controller.nightModeEnabled,
            onChanged: (v) {
              widget.controller.setNightModeEnabled(v);
            },
            label: Text(context.l10n.overnightCharging),
            sublabel: Text(context.l10n.topUpBeforeBedtimeThenPauseCharging),
          ),
          if (widget.controller.nightModeEnabled) ...[
            const SizedBox(height: 16),
            _buildTimePicker(
              label: context.l10n.bedtime,
              minutesSinceMidnight: widget.controller.nightModeSleepTime,
              onChanged: (minutes) {
                widget.controller.setNightModeSleepTime(minutes);
              },
            ),
            const SizedBox(height: 8),
            _buildTimePicker(
              label: context.l10n.wakeUpTime,
              minutesSinceMidnight: widget.controller.nightModeMorningTime,
              onChanged: (minutes) {
                widget.controller.setNightModeMorningTime(minutes);
              },
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.n2HoursBeforeSleepHoverAt80,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.7),
              ),
            ),
            _buildNoChargeWarning(),
          ],
        ],
      ),
    );
  }

  Widget _buildEmergencyFloorSection() {
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.lowBatteryProtection,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            context.l10n.ifTheBatteryDropsTo15Or,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }

  Widget _buildTimePicker({
    required String label,
    required int minutesSinceMidnight,
    required ValueChanged<int> onChanged,
  }) {
    final timeOfDay = TimeOfDay(
      hour: minutesSinceMidnight ~/ 60,
      minute: minutesSinceMidnight % 60,
    );

    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      trailing: Text(
        timeOfDay.format(context),
        style: Theme.of(context).textTheme.bodyLarge,
      ),
      onTap: () async {
        final picked = await showTimePicker(
          context: context,
          initialTime: timeOfDay,
        );
        if (picked != null) {
          onChanged(picked.hour * 60 + picked.minute);
        }
      },
    );
  }

  Widget _buildNoChargeWarning() {
    final sleepTime = widget.controller.nightModeSleepTime;
    final morningTime = widget.controller.nightModeMorningTime;

    final int noChargeWindow;
    if (sleepTime < morningTime) {
      noChargeWindow = morningTime - sleepTime;
    } else {
      noChargeWindow = (1440 - sleepTime) + morningTime;
    }

    if (noChargeWindow <= 600) {
      return const SizedBox.shrink();
    }

    final hours = noChargeWindow ~/ 60;

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: Theme.of(context).colorScheme.onErrorContainer,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.l10n.theNoChargeWindowIsHoursThe(hours),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _chargingModeDescription(ChargingMode mode) {
    switch (mode) {
      case ChargingMode.disabled:
        return context.l10n.theTabletWillChargeNormallyWheneverConnected;
      case ChargingMode.longevity:
        return context.l10n.bestForBatteryLifespanKeepsTheBattery;
      case ChargingMode.balanced:
        return context.l10n.aGoodBalanceBetweenBatteryHealthAnd;
      case ChargingMode.highAvailability:
        return context.l10n.keepsTheBatteryToppedUpBetween80;
    }
  }
}
