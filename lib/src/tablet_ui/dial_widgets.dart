import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/services/weather/weather_models.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';

const double dialCanvasWidth = 962;
const double dialCanvasHeight = 601;
const List<FontFeature> tabularFigures = [FontFeature.tabularFigures()];

class DialCanvas extends StatelessWidget {
  final Widget child;

  const DialCanvas({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: theme.backdrop.last,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final box = constraints.constrainSizeAndAttemptToPreserveAspectRatio(
            const Size(dialCanvasWidth, dialCanvasHeight),
          );
          final topInset = _canvasTopInset(
            media.padding.top - (constraints.maxHeight - box.height) / 2,
            box.height,
          );
          const aspectRatio = dialCanvasWidth / dialCanvasHeight;
          return Center(
            child: SizedBox.fromSize(
              size: box,
              child: FittedBox(
                fit: BoxFit.contain,
                child: SizedBox(
                  width: dialCanvasWidth + topInset * aspectRatio,
                  height: dialCanvasHeight + topInset,
                  child: ClipRect(
                    child: MediaQuery(
                      data: media.copyWith(
                        padding: EdgeInsets.only(top: topInset),
                      ),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  static double _canvasTopInset(double covered, double boxHeight) =>
      covered <= 0 || covered >= boxHeight
      ? 0
      : dialCanvasHeight * covered / (boxHeight - covered);
}

class DialStage extends StatelessWidget {
  final List<Widget> children;

  const DialStage({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DialBackdrop(),
        SafeArea(
          child: Stack(fit: StackFit.expand, children: children),
        ),
      ],
    );
  }
}

class DialBackdrop extends StatelessWidget {
  const DialBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: theme.backdrop,
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.46, -0.1),
                  radius: 0.85,
                  colors: [
                    theme.backdropGlow,
                    theme.backdropGlow.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.85, -0.8),
                  radius: 0.9,
                  colors: [
                    theme.backdropAccentGlow,
                    theme.backdropAccentGlow.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class GlassPane extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;

  const GlassPane({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(39)),
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: theme.pane,
        ),
        border: Border.all(color: theme.edge, width: 1),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: theme.specular,
            stops: theme.specularStops,
          ),
        ),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class _DimmedWhenDisabled extends StatelessWidget {
  final bool enabled;
  final double opacity;
  final Widget child;

  const _DimmedWhenDisabled({
    required this.enabled,
    required this.opacity,
    required this.child,
  });

  @override
  Widget build(BuildContext context) =>
      enabled ? child : Opacity(opacity: opacity, child: child);
}

class DialRoundButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String tooltip;
  final double size;
  final double iconSize;

  const DialRoundButton({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.tooltip,
    this.size = 49,
    this.iconSize = 22,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      button: true,
      label: tooltip,
      child: _DimmedWhenDisabled(
        enabled: onPressed != null,
        opacity: 0.4,
        child: Material(
          color: theme.buttonFill,
          shape: CircleBorder(side: BorderSide(color: theme.buttonLine)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, size: iconSize, color: theme.foreground),
            ),
          ),
        ),
      ),
    );
  }
}

class DialPillButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final List<Color>? gradient;
  final Color? ink;
  final double height;
  final double fontSize;
  final EdgeInsetsGeometry padding;

  const DialPillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.gradient,
    this.ink,
    this.height = 52,
    this.fontSize = 19,
    this.padding = const EdgeInsets.symmetric(horizontal: 22),
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final colors = gradient;
    final foreground = ink ?? theme.foreground;
    return _DimmedWhenDisabled(
      enabled: onPressed != null,
      opacity: 0.45,
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(height / 2),
            color: colors == null ? theme.soft : null,
            gradient: colors == null
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: colors,
                  ),
            border: Border.all(
              color: colors == null ? theme.buttonLine : theme.glint,
              width: colors == null ? 1 : 0.6,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(height / 2),
            onTap: onPressed,
            child: Padding(
              padding: padding,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: fontSize + 6, color: foreground),
                    const SizedBox(width: 10),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: foreground,
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class StatusDot extends StatelessWidget {
  final Color color;
  final double size;

  const StatusDot({super.key, required this.color, this.size = 9});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: color.withValues(alpha: 0.25), width: 3),
      ),
    );
  }
}

class DialPanelScaffold extends StatelessWidget {
  final String title;
  final VoidCallback? onBack;
  final Widget child;
  final Widget? trailing;
  final Key? titleKey;

  const DialPanelScaffold({
    super.key,
    required this.title,
    this.titleKey,
    required this.onBack,
    required this.child,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        const DialBackdrop(),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: theme.pane,
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(34, 0, 34, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 92,
                  child: Row(
                    children: [
                      DialRoundButton(
                        key: const Key('dial-panel-back'),
                        icon: LucideIcons.chevronLeft,
                        onPressed: onBack,
                        tooltip: 'Back',
                        size: 52,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          title,
                          key: titleKey,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.foreground,
                            fontSize: 32,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.95,
                          ),
                        ),
                      ),
                      ?trailing,
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 1, color: theme.border),
                const SizedBox(height: 18),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class DialTextField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final IconData? icon;
  final ValueChanged<String> onChanged;
  final TextCapitalization textCapitalization;

  const DialTextField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.icon,
    this.textCapitalization = TextCapitalization.none,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: theme.border),
    );
    return Material(
      type: MaterialType.transparency,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        textCapitalization: textCapitalization,
        style: TextStyle(color: theme.foreground, fontSize: 16),
        decoration: InputDecoration(
          isDense: true,
          constraints: const BoxConstraints(minHeight: 48),
          hintText: hint,
          hintStyle: TextStyle(color: theme.muted),
          prefixIcon: icon == null
              ? null
              : Icon(icon, color: theme.muted, size: 18),
          filled: true,
          fillColor: theme.soft,
          border: border,
          enabledBorder: border,
        ),
      ),
    );
  }
}

class DialSelectableTile extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;

  const DialSelectableTile({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final ink = selected ? theme.accentInk : theme.foreground;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? theme.accent : theme.soft,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: selected ? Colors.transparent : theme.border,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ink,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected ? ink : theme.muted,
                              fontSize: 14,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DialSettingRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget trailing;

  const DialSettingRow({
    super.key,
    required this.title,
    required this.trailing,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 68),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.border)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      subtitle!,
                      style: TextStyle(color: theme.muted, fontSize: 14.5),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          trailing,
        ],
      ),
    );
  }
}

class DialSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const DialSwitch({super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Switch(
      value: value,
      onChanged: onChanged,
      activeThumbColor: Colors.white,
      activeTrackColor: theme.active,
      inactiveThumbColor: Colors.white,
      inactiveTrackColor: theme.track,
      trackOutlineColor: WidgetStatePropertyAll(theme.border),
    );
  }
}

class DialSectionTitle extends StatelessWidget {
  final String text;

  const DialSectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Text(
      text,
      style: TextStyle(
        color: theme.foreground,
        fontSize: 26,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.9,
      ),
    );
  }
}

class DialCaption extends StatelessWidget {
  final String text;
  final int? maxLines;

  const DialCaption(this.text, {super.key, this.maxLines});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Text(
      text.toUpperCase(),
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      style: TextStyle(
        color: theme.mark,
        fontSize: 13,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.8,
      ),
    );
  }
}

const List<String> _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const List<String> _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

bool use24HourClock(BuildContext context) =>
    MediaQuery.maybeAlwaysUse24HourFormatOf(context) ?? false;

String formatClockTime(DateTime time, {bool use24Hour = false}) {
  final minutes = time.minute.toString().padLeft(2, '0');
  if (use24Hour) return '${time.hour.toString().padLeft(2, '0')}:$minutes';
  final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
  return '$hour:$minutes';
}

String formatMeridiem(DateTime time) => time.hour < 12 ? 'AM' : 'PM';

String formatClockWithMeridiem(DateTime time, {bool use24Hour = false}) =>
    use24Hour
    ? formatClockTime(time, use24Hour: true)
    : '${formatClockTime(time)} ${formatMeridiem(time)}';

String formatLongDate(DateTime time) =>
    '${_weekdays[time.weekday - 1]}, ${_months[time.month - 1]} ${time.day}';

String formatShortDate(DateTime time) =>
    '${_weekdays[time.weekday - 1].substring(0, 3)}, ${_months[time.month - 1].substring(0, 3)} ${time.day}';

String formatShortWeekday(DateTime time) =>
    _weekdays[time.weekday - 1].substring(0, 3);

String formatMonthDay(DateTime time) =>
    '${_months[time.month - 1].substring(0, 3)} ${time.day}';

String formatRelativeDay(
  DateTime time,
  DateTime now, {
  bool use24Hour = false,
}) {
  final day = DateTime(time.year, time.month, time.day);
  final today = DateTime(now.year, now.month, now.day);
  final difference = today.difference(day).inDays;
  final clock = formatClockWithMeridiem(time, use24Hour: use24Hour);
  if (difference == 0) return 'Today · $clock';
  if (difference == 1) return 'Yesterday · $clock';
  if (difference < 7) return '${formatShortWeekday(time)} · $clock';
  return '${formatMonthDay(time)} · $clock';
}

String formatGrams(double grams) => grams == grams.roundToDouble()
    ? '${grams.round()}'
    : grams.toStringAsFixed(1);

IconData weatherIconData(WeatherIcon icon) => switch (icon) {
  WeatherIcon.sun => LucideIcons.sun,
  WeatherIcon.moon => LucideIcons.moon,
  WeatherIcon.partlyCloudy => LucideIcons.cloudSun,
  WeatherIcon.cloud => LucideIcons.cloud,
  WeatherIcon.fog => LucideIcons.cloudFog,
  WeatherIcon.rain => LucideIcons.cloudRain,
  WeatherIcon.snow => LucideIcons.cloudSnow,
  WeatherIcon.storm => LucideIcons.cloudLightning,
};

String formatTemperature(double value) => '${value.round()}°';
