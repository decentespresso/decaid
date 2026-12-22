import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/controllers/charging_logic.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/models/keep_awake_occurrence.dart';
import 'package:reaprime/src/models/wake_schedule.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/sleep_timeout_preference.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/wake_time_row.dart';

const int _minutesPerDay = 24 * 60;
const int _sleepStepMinutes = 5;
const int _overnightStepMinutes = 15;
const int _longNoChargeMinutes = 10 * 60;

String chargingModeLabel(ChargingMode mode) => switch (mode) {
  ChargingMode.disabled => 'Always charge',
  ChargingMode.longevity => 'Lifespan',
  ChargingMode.balanced => 'Balanced',
  ChargingMode.highAvailability => 'Always ready',
};

String chargingModeDetail(ChargingMode mode) => switch (mode) {
  ChargingMode.disabled => 'No battery management.',
  ChargingMode.longevity =>
    'Keeps the battery between 45% and 55%. Good for a wall-mounted tablet.',
  ChargingMode.balanced =>
    'Keeps the battery between 40% and 80%. Good for a wall-mounted tablet.',
  ChargingMode.highAvailability =>
    'Keeps the battery between 80% and 95%, ready to unplug.',
};

String scalePowerLabel(ScalePowerMode mode) => switch (mode) {
  ScalePowerMode.disabled => 'Leave on',
  ScalePowerMode.displayOff => 'Display off',
  ScalePowerMode.disconnect => 'Disconnect',
};

class PowerTab extends StatefulWidget {
  final SettingsController settings;
  final PresenceController? presence;
  final BatteryController? battery;

  const PowerTab({
    super.key,
    required this.settings,
    required this.presence,
    required this.battery,
  });

  @override
  State<PowerTab> createState() => _PowerTabState();
}

class _PowerTabState extends State<PowerTab> {
  String? _openScheduleId;

  SettingsController get _settings => widget.settings;

  List<WakeSchedule> get _schedules =>
      keepAwakeSchedulesFromJson(_settings.wakeSchedules);

  Future<void> _saveSchedules(List<WakeSchedule> schedules) =>
      _settings.setWakeSchedules(WakeSchedule.serializeList(schedules));

  Future<void> _addSchedule() {
    final schedule = WakeSchedule.create(
      hour: 7,
      minute: 0,
      daysOfWeek: const {
        DateTime.monday,
        DateTime.tuesday,
        DateTime.wednesday,
        DateTime.thursday,
        DateTime.friday,
      },
    );
    setState(() => _openScheduleId = schedule.id);
    return _saveSchedules([..._schedules, schedule]);
  }

  Future<void> _replaceSchedule(WakeSchedule updated) => _saveSchedules([
    for (final schedule in _schedules)
      schedule.id == updated.id ? updated : schedule,
  ]);

  Future<void> _removeSchedule(String id) => _saveSchedules([
    for (final schedule in _schedules)
      if (schedule.id != id) schedule,
  ]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settings,
      builder: (context, _) => SettingsTabBody(
        title: 'Power & schedule',
        children: [
          ..._buildSleep(context),
          ..._buildWakeTimes(),
          const SizedBox(height: 22),
          ..._buildBattery(context),
          const SizedBox(height: 22),
          ..._buildScale(),
        ],
      ),
    );
  }

  List<Widget> _buildSleep(BuildContext context) {
    final minutes = _settings.sleepTimeoutMinutes;
    final keepAwakeUntil = widget.presence?.keepAwakeUntil;
    return [
      DialSettingRow(
        title: 'Sleep when idle',
        subtitle: 'Puts the machine to sleep when nobody uses it',
        trailing: DialSwitch(
          key: const Key('power-sleep-enabled'),
          value: _settings.userPresenceEnabled,
          onChanged: _settings.setUserPresenceEnabled,
        ),
      ),
      if (_settings.userPresenceEnabled)
        EditorStepper(
          id: 'power-sleep',
          label: 'Sleep after',
          value: minutes.toDouble(),
          min: kMinSleepTimeoutPreferenceMinutes.toDouble(),
          max: kMaxSleepTimeoutPreferenceMinutes.toDouble(),
          step: _sleepStepMinutes.toDouble(),
          format: (value) => value == 0 ? 'Never' : '${value.round()} min',
          onChanged: (value) => _settings.setSleepTimeoutMinutes(value.round()),
        ),
      if (keepAwakeUntil != null)
        SettingsNote(
          'Staying awake until '
          '${formatClockWithMeridiem(keepAwakeUntil, use24Hour: use24HourClock(context))}',
          key: const Key('power-awake-until'),
        ),
    ];
  }

  List<Widget> _buildWakeTimes() => [
    const Padding(
      padding: EdgeInsets.only(top: 18, bottom: 4),
      child: DialCaption('Wake times'),
    ),
    for (final schedule in _schedules)
      WakeTimeRow(
        key: Key('wake-${schedule.id}'),
        schedule: schedule,
        expanded: schedule.id == _openScheduleId,
        onToggleExpanded: () => setState(
          () => _openScheduleId = schedule.id == _openScheduleId
              ? null
              : schedule.id,
        ),
        onChanged: _replaceSchedule,
        onRemove: () => _removeSchedule(schedule.id),
      ),
    Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Align(
        alignment: Alignment.centerLeft,
        child: DialPillButton(
          key: const Key('power-add-wake'),
          label: 'Add wake time',
          icon: LucideIcons.plus,
          fontSize: 16,
          onPressed: _addSchedule,
        ),
      ),
    ),
  ];

  List<Widget> _buildBattery(BuildContext context) {
    final battery = widget.battery;
    return [
      const DialCaption('Tablet battery'),
      const SizedBox(height: 6),
      if (battery == null)
        const _BatteryStatus(null, supported: false)
      else
        StreamBuilder<ChargingState>(
          stream: battery.chargingState,
          initialData: battery.currentChargingState,
          builder: (context, snapshot) => _BatteryStatus(snapshot.data),
        ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final mode in ChargingMode.values)
            DialChoicePill(
              key: Key('power-charging-${mode.name}'),
              label: chargingModeLabel(mode),
              selected: mode == _settings.chargingMode,
              onTap: () => _settings.setChargingMode(mode),
            ),
        ],
      ),
      SettingsNote(
        '${chargingModeDetail(_settings.chargingMode)} This works while the '
        'machine is connected and powers the tablet over USB. A change can '
        'take a minute. Charging always resumes at 15%.',
        key: const Key('power-charging-detail'),
      ),
      if (_settings.chargingMode != ChargingMode.disabled)
        ..._buildOvernight(context),
    ];
  }

  List<Widget> _buildOvernight(BuildContext context) {
    final bedtime = _settings.nightModeSleepTime;
    final morning = _settings.nightModeMorningTime;
    final noChargeMinutes = (morning - bedtime) % _minutesPerDay;
    return [
      DialSettingRow(
        title: 'Overnight charging',
        subtitle: 'Tops up before bedtime, then stops charging until morning',
        trailing: DialSwitch(
          key: const Key('power-overnight'),
          value: _settings.nightModeEnabled,
          onChanged: _settings.setNightModeEnabled,
        ),
      ),
      if (_settings.nightModeEnabled) ...[
        _buildClockStepper(
          context,
          id: 'power-bedtime',
          label: 'Bedtime',
          minutes: bedtime,
          onChanged: _settings.setNightModeSleepTime,
        ),
        _buildClockStepper(
          context,
          id: 'power-morning',
          label: 'Morning',
          minutes: morning,
          onChanged: _settings.setNightModeMorningTime,
        ),
        if (noChargeMinutes > _longNoChargeMinutes)
          SettingsNote(
            'The tablet does not charge for ${noChargeMinutes ~/ 60} hours. '
            'The battery may run low.',
            key: const Key('power-overnight-warning'),
            warning: true,
          ),
      ],
    ];
  }

  Widget _buildClockStepper(
    BuildContext context, {
    required String id,
    required String label,
    required int minutes,
    required ValueChanged<int> onChanged,
  }) {
    void move(int delta) => onChanged((minutes + delta) % _minutesPerDay);
    return EditorStepRow(
      id: id,
      label: label,
      value: formatMinuteOfDay(minutes, use24Hour: use24HourClock(context)),
      onDecrease: () => move(-_overnightStepMinutes),
      onIncrease: () => move(_overnightStepMinutes),
    );
  }

  List<Widget> _buildScale() => [
    const DialCaption('Scale when the machine sleeps'),
    const SizedBox(height: 10),
    Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final mode in ScalePowerMode.values)
          DialChoicePill(
            key: Key('power-scale-${mode.name}'),
            label: scalePowerLabel(mode),
            selected: mode == _settings.scalePowerMode,
            onTap: () => _settings.setScalePowerMode(mode),
          ),
      ],
    ),
    const SizedBox(height: 12),
  ];
}

class _BatteryStatus extends StatelessWidget {
  final ChargingState? state;
  final bool supported;

  const _BatteryStatus(this.state, {this.supported = true});

  String get _label {
    if (!supported) return 'Battery status is not available on this device';
    final current = state;
    if (current == null) return 'Waiting for the machine';
    final power = current.isEmergency
        ? 'charging, battery is low'
        : current.usbChargerOn
        ? 'USB power on'
        : 'USB power off';
    return '${current.batteryPercent}% · $power';
  }

  @override
  Widget build(BuildContext context) => Text(
    _label,
    key: const Key('power-battery-status'),
    style: TextStyle(
      color: DialThemeScope.of(context).foreground,
      fontSize: 18,
      fontWeight: FontWeight.w600,
    ),
  );
}
