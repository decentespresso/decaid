import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/models/wake_schedule.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';

const int _minutesPerDay = 24 * 60;
const int _timeStepMinutes = 5;
const int _stayOnStepMinutes = 15;
const int _maxStayOnMinutes = 12 * 60;
const List<String> _dayNames = [
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
  'Sun',
];
const Set<int> _everyDay = {1, 2, 3, 4, 5, 6, 7};

String formatMinuteOfDay(int minutes, {bool use24Hour = false}) =>
    formatClockWithMeridiem(
      DateTime(2000, 1, 1, minutes ~/ 60, minutes % 60),
      use24Hour: use24Hour,
    );

Set<int> scheduleDays(WakeSchedule schedule) =>
    schedule.daysOfWeek.isEmpty ? _everyDay : schedule.daysOfWeek;

String describeDays(WakeSchedule schedule) {
  final days = scheduleDays(schedule);
  if (days.length == _everyDay.length) return 'Every day';
  return [
    for (final day in _everyDay)
      if (days.contains(day)) _dayNames[day - 1],
  ].join(' ');
}

class WakeTimeRow extends StatelessWidget {
  final WakeSchedule schedule;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final ValueChanged<WakeSchedule> onChanged;
  final VoidCallback onRemove;

  const WakeTimeRow({
    super.key,
    required this.schedule,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onChanged,
    required this.onRemove,
  });

  int get _minuteOfDay => schedule.hour * 60 + schedule.minute;

  void _moveTime(int delta) {
    final minutes = (_minuteOfDay + delta) % _minutesPerDay;
    onChanged(schedule.copyWith(hour: minutes ~/ 60, minute: minutes % 60));
  }

  void _moveStayOn(int delta) {
    final minutes = ((schedule.keepAwakeFor ?? 0) + delta).clamp(
      0,
      _maxStayOnMinutes,
    );
    onChanged(
      schedule.copyWith(keepAwakeFor: minutes, clearKeepAwakeFor: minutes == 0),
    );
  }

  void _toggleDay(int day) {
    final days = {...scheduleDays(schedule)};
    if (!days.remove(day)) days.add(day);
    if (days.isEmpty) return;
    onChanged(
      schedule.copyWith(
        daysOfWeek: days.length == _everyDay.length ? const {} : days,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final stayOn = schedule.keepAwakeFor ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 68,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: theme.border)),
          ),
          child: Row(
            children: [
              Expanded(child: _buildSummary(context, theme, stayOn)),
              const SizedBox(width: 12),
              DialSwitch(
                key: Key('wake-${schedule.id}-enabled'),
                value: schedule.enabled,
                onChanged: (enabled) =>
                    onChanged(schedule.copyWith(enabled: enabled)),
              ),
            ],
          ),
        ),
        if (expanded) ..._buildEditor(context, stayOn),
      ],
    );
  }

  Widget _buildSummary(BuildContext context, DialTheme theme, int stayOn) {
    final time = formatMinuteOfDay(
      _minuteOfDay,
      use24Hour: use24HourClock(context),
    );
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: Key('wake-${schedule.id}-open'),
        borderRadius: BorderRadius.circular(14),
        onTap: onToggleExpanded,
        child: Row(
          children: [
            SizedBox(
              width: 104,
              child: Text(
                time,
                key: Key('wake-${schedule.id}-time'),
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  fontFeatures: tabularFigures,
                ),
              ),
            ),
            Expanded(
              child: Text(
                [
                  describeDays(schedule),
                  if (stayOn > 0) 'stay on $stayOn min',
                ].join(' · '),
                key: Key('wake-${schedule.id}-days'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.muted, fontSize: 15),
              ),
            ),
            Icon(
              expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
              size: 20,
              color: theme.muted,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildEditor(BuildContext context, int stayOn) => [
    EditorStepRow(
      id: 'wake-${schedule.id}-clock',
      label: 'Time',
      value: formatMinuteOfDay(
        _minuteOfDay,
        use24Hour: use24HourClock(context),
      ),
      onDecrease: () => _moveTime(-_timeStepMinutes),
      onIncrease: () => _moveTime(_timeStepMinutes),
    ),
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final day in _everyDay)
            _DayButton(
              key: Key('wake-${schedule.id}-day-$day'),
              name: _dayNames[day - 1],
              selected: scheduleDays(schedule).contains(day),
              onTap: () => _toggleDay(day),
            ),
        ],
      ),
    ),
    EditorStepRow(
      id: 'wake-${schedule.id}-stay',
      label: 'Stay on',
      value: stayOn == 0 ? 'Off' : '$stayOn min',
      onDecrease: stayOn > 0 ? () => _moveStayOn(-_stayOnStepMinutes) : null,
      onIncrease: stayOn < _maxStayOnMinutes
          ? () => _moveStayOn(_stayOnStepMinutes)
          : null,
    ),
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Align(
        alignment: Alignment.centerRight,
        child: DialPillButton(
          key: Key('wake-${schedule.id}-remove'),
          label: 'Remove',
          icon: LucideIcons.trash2,
          fontSize: 16,
          onPressed: onRemove,
        ),
      ),
    ),
  ];
}

class _DayButton extends StatelessWidget {
  final String name;
  final bool selected;
  final VoidCallback onTap;

  const _DayButton({
    super.key,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? theme.accent : theme.soft,
        shape: CircleBorder(
          side: BorderSide(color: selected ? theme.accent : theme.border),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 52,
            height: 52,
            child: Center(
              child: Text(
                name,
                style: TextStyle(
                  color: selected ? theme.accentInk : theme.foreground,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
