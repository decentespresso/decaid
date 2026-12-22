import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/services/weather/weather_models.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

class HomeFooterStrip extends StatelessWidget {
  final DateTime now;
  final WeatherSnapshot? weather;
  final VoidCallback onOpenPhotoFrame;
  final VoidCallback onOpenWeather;
  final Widget? scaleStrip;

  const HomeFooterStrip({
    super.key,
    required this.now,
    required this.weather,
    required this.onOpenPhotoFrame,
    required this.onOpenWeather,
    this.scaleStrip,
  });

  String _weatherLabel(WeatherSnapshot? snapshot) {
    if (snapshot == null) return scaleStrip == null ? 'Weather' : '';
    final temperature = formatTemperature(snapshot.temperature);
    return scaleStrip == null
        ? '$temperature  ${snapshot.conditionLabel}'
        : temperature;
  }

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
                        _weatherLabel(snapshot),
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
          ?scaleStrip,
          DialRoundButton(
            key: const Key('home-photo-frame'),
            icon: LucideIcons.image,
            tooltip: 'Photo frame',
            size: 48,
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
