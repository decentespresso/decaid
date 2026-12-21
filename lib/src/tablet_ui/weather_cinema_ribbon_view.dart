import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:reaprime/src/services/weather/weather_models.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/weather_atmosphere_layer.dart';

const double _canvasWidth = dialCanvasWidth;
const double _canvasHeight = dialCanvasHeight;
const double _dockTop = weatherAtmosphereHeight;
const double _dockHeight = _canvasHeight - _dockTop;
const int _weatherArtDecodeWidth = 1280;
const int _weatherArtTintDecodeWidth = 32;

const Color _inkPrimary = Color(0xFFFFFEFA);
const Color _inkForeground = Color(0xFFFFFDF7);
const Color _inkMuted = Color(0xFFC7CFD5);
const Color _inkRule = Color(0x25E2EFFF);
const Color _inkAmber = Color(0xFFFFCB87);
const Color _inkStoryAccent = Color(0xFFFFDDA4);
const Color _inkBlue = Color(0xFFA1D9FF);
const Color _inkTrack = Color(0x24D2E3F0);
const Color _dockBaseColor = Color(0xFF0C1722);

enum WeatherArtMood {
  sunny('assets/weather_art/weather_sunny.jpg', verticalOffset: 0),
  rain('assets/weather_art/weather_rain.jpg', verticalOffset: -23),
  night('assets/weather_art/weather_night.jpg', verticalOffset: -99),
  storm('assets/weather_art/weather_storm.jpg', verticalOffset: -110);

  final String assetPath;
  final double verticalOffset;
  const WeatherArtMood(this.assetPath, {required this.verticalOffset});

  static WeatherArtMood fromSnapshot(WeatherSnapshot snapshot) {
    final icon = snapshot.condition.icon;
    return switch (icon) {
      WeatherIcon.storm => WeatherArtMood.storm,
      WeatherIcon.rain || WeatherIcon.snow => WeatherArtMood.rain,
      WeatherIcon.fog || WeatherIcon.cloud =>
        snapshot.isDay ? WeatherArtMood.rain : WeatherArtMood.night,
      WeatherIcon.sun || WeatherIcon.moon || WeatherIcon.partlyCloudy =>
        snapshot.isDay ? WeatherArtMood.sunny : WeatherArtMood.night,
    };
  }
}

ImageProvider weatherArtImageProvider(WeatherArtMood mood) =>
    ResizeImage(AssetImage(mood.assetPath), width: _weatherArtDecodeWidth);

ImageProvider weatherArtTintImageProvider(WeatherArtMood mood) =>
    ResizeImage(AssetImage(mood.assetPath), width: _weatherArtTintDecodeWidth);

String formatWeatherLocationShort(WeatherLocation location) {
  final admin = location.admin1?.trim();
  if (admin != null && admin.isNotEmpty) {
    return '${location.name}, $admin';
  }
  final country = location.country?.trim();
  if (country != null && country.isNotEmpty) {
    return '${location.name}, $country';
  }
  return location.name;
}

List<HourlyForecast> selectNextHours(
  WeatherSnapshot snapshot,
  DateTime now, {
  int count = 13,
}) {
  if (snapshot.hourlyForecast.isEmpty) return const [];
  final floorHour = DateTime(now.year, now.month, now.day, now.hour);
  var startIndex = snapshot.hourlyForecast.indexWhere(
    (entry) => !entry.time.isBefore(floorHour),
  );
  if (startIndex < 0) startIndex = 0;
  final slice = snapshot.hourlyForecast.skip(startIndex).take(count).toList();
  return slice.isEmpty ? snapshot.hourlyForecast.take(count).toList() : slice;
}

({String lead, String highlight}) buildWeatherStory(
  WeatherSnapshot snapshot,
  DateTime now, {
  bool use24Hour = false,
}) {
  final upcoming = selectNextHours(snapshot, now, count: 13);
  final currentIcon = snapshot.condition.icon;
  final windText =
      '${snapshot.windSpeed.round()} ${snapshot.unit.windSpeedLabel} winds';

  bool isWetHour(HourlyForecast hour) {
    final icon = hour.condition.icon;
    return icon == WeatherIcon.rain ||
        icon == WeatherIcon.snow ||
        icon == WeatherIcon.storm ||
        (hour.precipitationProbability ?? 0) >= 40;
  }

  final stormHours = upcoming
      .where((hour) => hour.condition.icon == WeatherIcon.storm)
      .toList();
  if (currentIcon == WeatherIcon.storm || stormHours.isNotEmpty) {
    final peak = _peakPrecipWindow(upcoming);
    final lead = peak != null
        ? 'Storms peak ${_formatHourRange(peak.$1, peak.$2, use24Hour: use24Hour)}'
        : 'Storms in the area';
    return (lead: lead, highlight: windText);
  }

  final currentlyWet =
      currentIcon == WeatherIcon.rain || currentIcon == WeatherIcon.snow;
  if (currentlyWet) {
    final dryIndex = upcoming.indexWhere(
      (hour) => !isWetHour(hour) && hour.time.isAfter(now),
    );
    final precipWord = currentIcon == WeatherIcon.snow ? 'Snow' : 'Rain';
    if (dryIndex > 0) {
      final clearAt = upcoming[dryIndex].time;
      final minTemp = _minTemp(upcoming, snapshot.temperature);
      return (
        lead:
            '$precipWord easing by ${_formatHour(clearAt, use24Hour: use24Hour)}',
        highlight: 'Low of ${formatTemperature(minTemp)}',
      );
    }
    final maxProb = _maxPrecip(upcoming);
    return (
      lead: '$precipWord through the next few hours',
      highlight: maxProb > 0 ? '$maxProb% chance of rain' : windText,
    );
  }

  final firstWetIndex = upcoming.indexWhere(
    (hour) => isWetHour(hour) && hour.time.isAfter(now),
  );
  if (firstWetIndex > 0) {
    final wetAt = upcoming[firstWetIndex].time;
    final maxProb = _maxPrecip(upcoming);
    final pct = maxProb > 0 ? maxProb : 60;
    return (
      lead: 'Dry until ${_formatHour(wetAt, use24Hour: use24Hour)}',
      highlight: '$pct% chance of rain',
    );
  }

  if (!snapshot.isDay) {
    final low = _minTemp(upcoming, snapshot.temperature);
    final lead = currentIcon == WeatherIcon.moon
        ? 'Cool, clear night'
        : 'Calm, ${snapshot.conditionLabel.toLowerCase()} night';
    return (lead: lead, highlight: 'Low of ${formatTemperature(low)}');
  }

  if (upcoming.length >= 2) {
    var peak = upcoming.first;
    var trough = upcoming.first;
    for (final hour in upcoming) {
      if (hour.temperature > peak.temperature) peak = hour;
      if (hour.temperature < trough.temperature) trough = hour;
    }
    final warmDelta = (peak.temperature - snapshot.temperature).round();
    final coolDelta = (snapshot.temperature - trough.temperature).round();
    final clearLead = currentIcon == WeatherIcon.sun
        ? 'Clear through sunset'
        : '${snapshot.conditionLabel} skies ahead';
    if (warmDelta >= 3) {
      return (
        lead: clearLead,
        highlight:
            '+$warmDelta° by ${_formatHour(peak.time, use24Hour: use24Hour)}',
      );
    }
    if (coolDelta >= 3) {
      return (
        lead: clearLead,
        highlight:
            'Cooling to ${formatTemperature(trough.temperature)} by ${_formatHour(trough.time, use24Hour: use24Hour)}',
      );
    }
  }

  if (snapshot.dailyForecast.isNotEmpty) {
    final today = snapshot.dailyForecast.first;
    return (
      lead: '${snapshot.conditionLabel} conditions',
      highlight:
          'High ${formatTemperature(today.high)} · Low ${formatTemperature(today.low)}',
    );
  }

  return (
    lead: '${snapshot.conditionLabel} now',
    highlight: 'Feels like ${formatTemperature(snapshot.feelsLike)}',
  );
}

int _maxPrecip(List<HourlyForecast> hours) {
  var maxProb = 0;
  for (final hour in hours) {
    final prob = hour.precipitationProbability ?? 0;
    if (prob > maxProb) maxProb = prob;
  }
  return maxProb;
}

double _minTemp(List<HourlyForecast> hours, double fallback) {
  if (hours.isEmpty) return fallback;
  var low = fallback;
  for (final hour in hours) {
    if (hour.temperature < low) low = hour.temperature;
  }
  return low;
}

(DateTime, DateTime)? _peakPrecipWindow(List<HourlyForecast> hours) {
  if (hours.isEmpty) return null;
  final maxProb = _maxPrecip(hours);
  if (maxProb < 30) return null;
  final threshold = math.max(30, maxProb - 10);
  DateTime? start;
  DateTime? end;
  for (final hour in hours) {
    if ((hour.precipitationProbability ?? 0) >= threshold) {
      start ??= hour.time;
      end = hour.time;
    } else if (start != null) {
      break;
    }
  }
  if (start == null || end == null) return null;
  if (start == end) {
    end = start.add(const Duration(hours: 2));
  }
  return (start, end);
}

String _formatHour(DateTime time, {bool use24Hour = false}) {
  if (use24Hour) {
    return '${time.hour.toString().padLeft(2, '0')}:00';
  }
  final h = time.hour % 12 == 0 ? 12 : time.hour % 12;
  return '$h ${formatMeridiem(time)}';
}

String _formatHourRange(
  DateTime start,
  DateTime end, {
  bool use24Hour = false,
}) {
  if (use24Hour) {
    return '${_formatHour(start, use24Hour: true)}–${_formatHour(end, use24Hour: true)}';
  }
  final samePeriod = (start.hour < 12) == (end.hour < 12);
  final s = start.hour % 12 == 0 ? 12 : start.hour % 12;
  final e = end.hour % 12 == 0 ? 12 : end.hour % 12;
  if (samePeriod) {
    return '$s–$e ${formatMeridiem(end)}';
  }
  return '$s ${formatMeridiem(start)}–$e ${formatMeridiem(end)}';
}

class WeatherCinemaRibbonView extends StatelessWidget {
  final WeatherSnapshot snapshot;
  final MachineReadiness readiness;
  final DateTime now;
  final WeatherAtmosphereResources? atmosphere;

  const WeatherCinemaRibbonView({
    super.key = const Key('weather-cinema-ribbon'),
    required this.snapshot,
    required this.readiness,
    required this.now,
    this.atmosphere,
  });

  @override
  Widget build(BuildContext context) {
    final mood = WeatherArtMood.fromSnapshot(snapshot);
    final use24Hour = use24HourClock(context);
    final upcoming = selectNextHours(snapshot, now, count: 13);
    final story = buildWeatherStory(snapshot, now, use24Hour: use24Hour);
    final days = snapshot.dailyForecast.take(5).toList();
    final maxRain = _maxPrecip(upcoming);

    return ColoredBox(
      color: _dockBaseColor,
      child: Center(
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: _canvasWidth,
            height: _canvasHeight,
            child: ClipRect(
              child: DefaultTextStyle(
                style: const TextStyle(
                  fontFamily: dialFontFamily,
                  color: _inkPrimary,
                  fontSize: 18,
                  height: 1.2,
                  fontWeight: FontWeight.w400,
                  fontFeatures: tabularFigures,
                  decoration: TextDecoration.none,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      key: const Key('weather-backdrop-layer'),
                      child: _CinemaBackdrop(mood: mood),
                    ),
                    Positioned(
                      left: 0,
                      top: 0,
                      width: weatherAtmosphereWidth,
                      height: weatherAtmosphereHeight,
                      child: RepaintBoundary(
                        key: const Key('weather-atmosphere-layer'),
                        child: IgnorePointer(
                          child: WeatherAtmosphereLayer(
                            mood: WeatherAtmosphereMood.fromSnapshot(snapshot),
                            resources: atmosphere,
                          ),
                        ),
                      ),
                    ),
                    RepaintBoundary(
                      key: const Key('weather-foreground-layer'),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _FloatingHeader(
                            snapshot: snapshot,
                            readiness: readiness,
                            now: now,
                            use24Hour: use24Hour,
                            story: story,
                          ),
                          Positioned(
                            left: 0,
                            top: _dockTop,
                            width: _canvasWidth,
                            height: _dockHeight,
                            child: _CinemaDock(
                              mood: mood,
                              snapshot: snapshot,
                              upcoming: upcoming,
                              days: days,
                              maxRain: maxRain,
                              now: now,
                              use24Hour: use24Hour,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CinemaBackdrop extends StatelessWidget {
  final WeatherArtMood mood;

  const _CinemaBackdrop({required this.mood});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: 0,
          top: mood.verticalOffset,
          width: _canvasWidth,
          height: _canvasHeight,
          child: _WeatherArtBackdrop(mood: mood),
        ),
        const IgnorePointer(
          child: CustomPaint(isComplex: true, painter: _CinemaScrimPainter()),
        ),
      ],
    );
  }
}

class _WeatherArtBackdrop extends StatelessWidget {
  final WeatherArtMood mood;

  const _WeatherArtBackdrop({required this.mood});

  @override
  Widget build(BuildContext context) {
    return Image(
      key: ValueKey('weather-art-${mood.name}'),
      image: weatherArtImageProvider(mood),
      fit: BoxFit.cover,
      alignment: Alignment.center,
      gaplessPlayback: true,
      filterQuality: FilterQuality.low,
      errorBuilder: (context, error, stackTrace) =>
          _MoodGradientFallback(mood: mood),
    );
  }
}

class _MoodGradientFallback extends StatelessWidget {
  final WeatherArtMood mood;

  const _MoodGradientFallback({required this.mood});

  @override
  Widget build(BuildContext context) {
    final colors = switch (mood) {
      WeatherArtMood.sunny => const [
        Color(0xFF425E74),
        Color(0xFFE0A46C),
        Color(0xFF1B2B38),
      ],
      WeatherArtMood.rain => const [
        Color(0xFF283A4B),
        Color(0xFF53697B),
        Color(0xFF13222E),
      ],
      WeatherArtMood.night => const [
        Color(0xFF0E172E),
        Color(0xFF273452),
        Color(0xFF0D1624),
      ],
      WeatherArtMood.storm => const [
        Color(0xFF1B1C32),
        Color(0xFF52445C),
        Color(0xFF101824),
      ],
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ),
      ),
    );
  }
}

class _CinemaScrimPainter extends CustomPainter {
  const _CinemaScrimPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final full = Offset.zero & size;
    final vertical = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: [0.0, 0.35, 0.48, 0.64, 0.86],
        colors: [
          Color(0x88041222),
          Color(0x00041222),
          Color(0x00041222),
          Color(0xB0081521),
          Color(0xFF08121D),
        ],
      ).createShader(full);
    canvas.drawRect(full, vertical);

    _drawEllipseGlow(
      canvas,
      center: const Offset(107, 89),
      rx: 556,
      ry: 328,
      colors: const [Color(0xAD0B2139), Color(0x000B2139)],
      stops: const [0.0, 0.83],
    );
    _drawEllipseGlow(
      canvas,
      center: const Offset(177, 267),
      rx: 386,
      ry: 170,
      colors: const [Color(0x9103111C), Color(0x0003111C)],
      stops: const [0.0, 0.96],
    );
    _drawEllipseGlow(
      canvas,
      center: const Offset(82, 351),
      rx: 450,
      ry: 116,
      colors: const [Color(0x9E061323), Color(0x00061323)],
      stops: const [0.0, 1.0],
    );
    _drawEllipseGlow(
      canvas,
      center: const Offset(923, 86),
      rx: 333,
      ry: 301,
      colors: const [Color(0xAC081522), Color(0x00081522)],
      stops: const [0.0, 0.85],
    );
    _drawEllipseGlow(
      canvas,
      center: const Offset(818, 139),
      rx: 190,
      ry: 70,
      colors: const [Color(0x88091420), Color(0x00091420)],
      stops: const [0.0, 0.95],
    );
  }

  void _drawEllipseGlow(
    Canvas canvas, {
    required Offset center,
    required double rx,
    required double ry,
    required List<Color> colors,
    required List<double> stops,
  }) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(1, ry / rx);
    final rect = Rect.fromCircle(center: Offset.zero, radius: rx);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: colors,
        stops: stops,
      ).createShader(rect);
    canvas.drawCircle(Offset.zero, rx, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CinemaScrimPainter oldDelegate) => false;
}

const List<Shadow> _floatTextShadow = [
  Shadow(color: Color(0x3B0B141F), offset: Offset(0, 1), blurRadius: 4),
  Shadow(color: Color(0x26031021), offset: Offset(0, 3), blurRadius: 18),
];

class _FloatingHeader extends StatelessWidget {
  final WeatherSnapshot snapshot;
  final MachineReadiness readiness;
  final DateTime now;
  final bool use24Hour;
  final ({String lead, String highlight}) story;

  const _FloatingHeader({
    required this.snapshot,
    required this.readiness,
    required this.now,
    required this.use24Hour,
    required this.story,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          left: 35,
          top: 20,
          child: _CinemaClock(now: now, use24Hour: use24Hour),
        ),
        Positioned(
          left: 40,
          top: 154,
          child: Text(
            formatLongDate(now),
            style: const TextStyle(
              fontSize: 22,
              letterSpacing: -0.3,
              color: _inkPrimary,
              shadows: _floatTextShadow,
            ),
          ),
        ),
        Positioned(
          left: 39,
          top: 204,
          width: 630,
          child: _HeroWeatherRow(snapshot: snapshot),
        ),
        Positioned(
          left: 40,
          top: 327,
          width: 885,
          child: Row(
            children: [
              Expanded(child: _StoryHeadline(story: story)),
              const SizedBox(width: 20),
              _CinemaReadinessPill(readiness: readiness),
            ],
          ),
        ),
        Positioned(
          left: 565,
          top: 36,
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _LocationLabel(location: snapshot.location),
              const SizedBox(height: 18),
              _SolarArcBlock(
                snapshot: snapshot,
                now: now,
                use24Hour: use24Hour,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StoryHeadline extends StatelessWidget {
  final ({String lead, String highlight}) story;

  const _StoryHeadline({required this.story});

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: story.lead),
          TextSpan(
            text: ' · ',
            style: TextStyle(color: _inkPrimary.withValues(alpha: 0.72)),
          ),
          TextSpan(
            text: story.highlight,
            style: const TextStyle(color: _inkStoryAccent),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 26,
        height: 1.22,
        letterSpacing: -0.46,
        color: _inkPrimary,
        shadows: _floatTextShadow,
      ),
    );
  }
}

class _CinemaClock extends StatelessWidget {
  final DateTime now;
  final bool use24Hour;

  const _CinemaClock({required this.now, required this.use24Hour});

  @override
  Widget build(BuildContext context) {
    final clock = formatClockTime(now, use24Hour: use24Hour);
    return Row(
      key: const Key('ambient-clock'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          clock,
          style: const TextStyle(
            fontSize: 133,
            height: 0.98,
            letterSpacing: -5.45,
            fontWeight: FontWeight.w400,
            color: _inkPrimary,
            fontFeatures: tabularFigures,
            shadows: _floatTextShadow,
          ),
        ),
        if (!use24Hour) ...[
          const SizedBox(width: 11),
          Text(
            formatMeridiem(now),
            style: const TextStyle(
              fontSize: 22,
              height: 1,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.9,
              color: Color(0xFFF9F4EA),
              shadows: _floatTextShadow,
            ),
          ),
        ],
      ],
    );
  }
}

class _HeroWeatherRow extends StatelessWidget {
  final WeatherSnapshot snapshot;

  const _HeroWeatherRow({required this.snapshot});

  @override
  Widget build(BuildContext context) {
    return Row(
      key: const Key('ambient-weather'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '${snapshot.temperature.round()}'),
              const TextSpan(
                text: '°',
                style: TextStyle(fontSize: 72, height: 0.96, letterSpacing: -4),
              ),
            ],
          ),
          style: const TextStyle(
            fontSize: 92,
            height: 0.96,
            letterSpacing: -2.1,
            fontWeight: FontWeight.w400,
            color: _inkPrimary,
            fontFeatures: tabularFigures,
            shadows: _floatTextShadow,
          ),
        ),
        const SizedBox(width: 17),
        _WeatherIconArt(icon: snapshot.condition.icon, size: 72),
        const SizedBox(width: 17),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                snapshot.conditionLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 26,
                  height: 1.15,
                  color: _inkPrimary,
                  shadows: _floatTextShadow,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Feels like ${formatTemperature(snapshot.feelsLike)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  height: 1.15,
                  color: _inkPrimary,
                  shadows: _floatTextShadow,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LocationLabel extends StatelessWidget {
  final WeatherLocation location;

  const _LocationLabel({required this.location});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 18,
          height: 18,
          child: CustomPaint(painter: _MapPinPainter(color: _inkPrimary)),
        ),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            formatWeatherLocationShort(location),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 22,
              height: 1.15,
              color: _inkPrimary,
              shadows: _floatTextShadow,
            ),
          ),
        ),
      ],
    );
  }
}

class _CinemaReadinessPill extends StatelessWidget {
  final MachineReadiness readiness;

  const _CinemaReadinessPill({required this.readiness});

  @override
  Widget build(BuildContext context) {
    final led = switch (readiness.kind) {
      MachineReadinessKind.ready => const Color(0xFF85E2B1),
      MachineReadinessKind.warmingUp => const Color(0xFFFFC277),
      MachineReadinessKind.refillWater ||
      MachineReadinessKind.attention => const Color(0xFFFF8A6B),
      _ => const Color(0xFFCED9E3),
    };
    final label = readiness.kind == MachineReadinessKind.disconnected
        ? 'Disconnected'
        : readiness.label;
    return Container(
      key: const Key('ambient-readiness'),
      height: 31,
      constraints: const BoxConstraints(maxWidth: 234),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 1),
      decoration: BoxDecoration(
        color: const Color(0xBD0E1929),
        borderRadius: BorderRadius.circular(100),
        border: Border.all(color: const Color(0x33FFFFFF), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: led,
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: led, blurRadius: 8)],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              semanticsLabel: readiness.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 15.5,
                height: 1,
                letterSpacing: 0.05,
                color: _inkPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SolarArcBlock extends StatelessWidget {
  final WeatherSnapshot snapshot;
  final DateTime now;
  final bool use24Hour;

  const _SolarArcBlock({
    required this.snapshot,
    required this.now,
    required this.use24Hour,
  });

  @override
  Widget build(BuildContext context) {
    final today = snapshot.dailyForecast.isNotEmpty
        ? snapshot.dailyForecast.first
        : null;
    final rise = today?.sunrise ?? DateTime(now.year, now.month, now.day, 6, 0);
    final set = today?.sunset ?? DateTime(now.year, now.month, now.day, 18, 0);
    final nowMins = now.hour * 60 + now.minute;
    final riseMins = rise.hour * 60 + rise.minute;
    final setMins = set.hour * 60 + set.minute;
    final night = nowMins < riseMins || nowMins > setMins;
    final span = night
        ? (1440 + riseMins - setMins)
        : math.max(1, setMins - riseMins);
    final elapsed = night
        ? (nowMins - setMins + 1440) % 1440
        : nowMins - riseMins;
    final progress = (elapsed / span).clamp(0.0, 1.0);
    final leftLabel = formatClockWithMeridiem(
      night ? set : rise,
      use24Hour: use24Hour,
    );
    final rightLabel = formatClockWithMeridiem(
      night ? rise : set,
      use24Hour: use24Hour,
    );
    return SizedBox(
      width: 172,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 172,
            height: 45,
            child: CustomPaint(
              painter: _SolarArcPainter(progress: progress, night: night),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    leftLabel,
                    style: const TextStyle(
                      fontSize: 14,
                      color: Color(0xFFF5F8FB),
                      shadows: _floatTextShadow,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    rightLabel,
                    style: const TextStyle(
                      fontSize: 14,
                      color: Color(0xFFF5F8FB),
                      shadows: _floatTextShadow,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SolarArcPainter extends CustomPainter {
  final double progress;
  final bool night;

  const _SolarArcPainter({required this.progress, required this.night});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    const left = 7.0;
    final right = w - 7.0;
    final baseY = h - 6.0;
    final ctrlY = 12.0 - baseY;
    final activeColor = night ? const Color(0xFFD4E5FF) : _inkAmber;
    const baseColor = Color(0xFFF5F8FB);

    canvas.drawLine(
      Offset(0, baseY),
      Offset(w, baseY),
      Paint()
        ..color = baseColor.withValues(alpha: 0.45)
        ..strokeWidth = 1,
    );

    final fullPath = Path()
      ..moveTo(left, baseY)
      ..quadraticBezierTo(w / 2, ctrlY, right, baseY);
    _drawDashedPath(
      canvas,
      fullPath,
      Paint()
        ..color = baseColor.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.55
        ..strokeCap = StrokeCap.round,
      dash: 2,
      gap: 4,
    );

    final t = progress;
    final x = left + (right - left) * t;
    final y = baseY - 4 * (baseY - 6) * t * (1 - t);
    final liveCtrlX = left + (w / 2 - left) * t;
    final liveCtrlY = baseY + (ctrlY - baseY) * t;
    final livePath = Path()
      ..moveTo(left, baseY)
      ..quadraticBezierTo(liveCtrlX, liveCtrlY, x, y);
    canvas.drawPath(
      livePath,
      Paint()
        ..color = activeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.3
        ..strokeCap = StrokeCap.round,
    );

    final endDot = Paint()..color = baseColor;
    canvas.drawCircle(Offset(left, baseY), 2.6, endDot);
    canvas.drawCircle(Offset(right, baseY), 2.6, endDot);

    canvas.drawCircle(
      Offset(x, y),
      12,
      Paint()..color = activeColor.withValues(alpha: 0.1),
    );
    canvas.drawCircle(
      Offset(x, y),
      8,
      Paint()..color = activeColor.withValues(alpha: 0.23),
    );
    if (night) {
      final moon = Path()
        ..moveTo(x + 1, y - 6)
        ..arcToPoint(
          Offset(x + 6, y + 2),
          radius: const Radius.circular(6.4),
          largeArc: true,
          clockwise: false,
        )
        ..quadraticBezierTo(x - 3, y + 3, x + 1, y - 6)
        ..close();
      canvas.drawPath(moon, Paint()..color = activeColor);
    } else {
      canvas.drawCircle(
        Offset(x, y),
        5.1,
        Paint()..color = const Color(0xFFFFD486),
      );
      canvas.drawCircle(
        Offset(x, y),
        5.1,
        Paint()
          ..color = const Color(0xFFFFF1B4)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SolarArcPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.night != night;
}

class _CinemaDock extends StatelessWidget {
  final WeatherArtMood mood;
  final WeatherSnapshot snapshot;
  final List<HourlyForecast> upcoming;
  final List<DailyForecast> days;
  final int maxRain;
  final DateTime now;
  final bool use24Hour;

  const _CinemaDock({
    required this.mood,
    required this.snapshot,
    required this.upcoming,
    required this.days,
    required this.maxRain,
    required this.now,
    required this.use24Hour,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: _dockBaseColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image(
            image: weatherArtTintImageProvider(mood),
            fit: BoxFit.cover,
            alignment: Alignment.bottomCenter,
            opacity: const AlwaysStoppedAnimation<double>(0.22),
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (context, error, stackTrace) =>
                const SizedBox.shrink(),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment(-0.85, -1),
                end: Alignment(0.85, 1),
                stops: [0.0, 0.42, 1.0],
                colors: [
                  Color(0x30455062),
                  Color(0x48081320),
                  Color(0xB307121D),
                ],
              ),
            ),
          ),
          const Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  stops: [0.0, 0.57, 1.0],
                  colors: [
                    Color(0x38FFFFFF),
                    Color(0x58FFFFFF),
                    Color(0x19FFFFFF),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 27,
            top: 20,
            width: 431,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'NEXT 12 HOURS',
                  style: TextStyle(
                    fontSize: 14,
                    height: 18 / 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.85,
                    color: _inkMuted,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CustomPaint(
                        painter: _WaterDropPainter(
                          color: maxRain > 0 ? _inkBlue : _inkMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '$maxRain% rain',
                      style: TextStyle(
                        fontSize: 15,
                        color: maxRain > 0 ? _inkBlue : _inkMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            left: 27,
            top: 58,
            width: 431,
            height: 129,
            child: CustomPaint(
              isComplex: true,
              painter: _HourlySplineChartPainter(
                hours: upcoming,
                fallbackTemp: snapshot.temperature,
                now: now,
                use24Hour: use24Hour,
              ),
            ),
          ),
          const Positioned(
            left: 485,
            top: 24,
            width: 1,
            height: 164,
            child: ColoredBox(color: _inkRule),
          ),
          const Positioned(
            left: 512,
            top: 21,
            child: Text(
              '5-DAY FORECAST',
              style: TextStyle(
                fontSize: 14,
                height: 18 / 14,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.85,
                color: _inkMuted,
              ),
            ),
          ),
          Positioned(
            left: 502,
            top: 51,
            width: 435,
            height: 162,
            child: _FiveDayStrip(days: days, currentTemp: snapshot.temperature),
          ),
        ],
      ),
    );
  }
}

class _HourlySplineChartPainter extends CustomPainter {
  final List<HourlyForecast> hours;
  final double fallbackTemp;
  final DateTime now;
  final bool use24Hour;

  const _HourlySplineChartPainter({
    required this.hours,
    required this.fallbackTemp,
    required this.now,
    required this.use24Hour,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final temps = hours.length >= 2
        ? [for (final item in hours) item.temperature]
        : [fallbackTemp, fallbackTemp];
    final probs = hours.length >= 2
        ? [for (final item in hours) item.precipitationProbability ?? 0]
        : [0, 0];
    final times = hours.length >= 2
        ? [for (final item in hours) item.time]
        : [now, now.add(const Duration(hours: 12))];

    final count = temps.length - 1;
    final maxT = temps.reduce(math.max);
    final minT = temps.reduce(math.min);
    final spanT = (maxT - minT).abs() < 0.01 ? 1.0 : (maxT - minT);
    final maxP = probs.reduce(math.max);
    final wet = maxP > 0;
    const gutter = 22.0;
    const top = 32.0;
    final bot = h - 29.0;
    final rainH = wet ? 26.0 : 0.0;

    double xAt(int i) => gutter + (w - 2 * gutter) * i / count;

    final pts = <Offset>[
      for (var i = 0; i <= count; i++)
        Offset(
          xAt(i),
          top + (maxT - temps[i]) / spanT * (bot - top - rainH - 6),
        ),
    ];

    final labelIndices = <int>[];
    if (count >= 12) {
      labelIndices.addAll([0, 2, 4, 6, 8, 10, 12]);
    } else {
      final step = math.max(1, (count / 6).round());
      for (var i = 0; i <= count; i += step) {
        labelIndices.add(i);
      }
      if (labelIndices.last != count) labelIndices.add(count);
    }

    canvas.drawLine(
      Offset(xAt(0), bot),
      Offset(xAt(count), bot),
      Paint()
        ..color = _inkRule
        ..strokeWidth = 1,
    );

    final guidePaint = Paint()
      ..color = const Color(0x38E5F3FE)
      ..strokeWidth = 1;
    for (final i in labelIndices) {
      final startY = pts[i].dy + 7;
      if (startY < bot) {
        final line = Path()
          ..moveTo(pts[i].dx, startY)
          ..lineTo(pts[i].dx, bot);
        _drawDashedPath(canvas, line, guidePaint, dash: 1, gap: 4);
      }
    }

    final linePath = _monotoneSpline(pts);
    final fillPath = Path.from(linePath)
      ..lineTo(xAt(count), bot)
      ..lineTo(xAt(0), bot)
      ..close();

    canvas.drawPath(
      fillPath,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x47FFC25E), Color(0x17FFC168), Color(0x0388CAF5)],
        ).createShader(Rect.fromLTRB(0, top, w, bot)),
    );

    if (wet) {
      final probPts = <Offset>[
        for (var i = 0; i <= count; i++)
          Offset(xAt(i), bot - (probs[i].clamp(0, 100) / 100.0) * (rainH - 2)),
      ];
      final barShader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x8C8AD6FF), Color(0x238AD6FF)],
      ).createShader(Rect.fromLTRB(0, bot - rainH, w, bot));
      final barPaint = Paint()..shader = barShader;
      for (var i = 0; i <= count; i++) {
        if (probs[i] > 0) {
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTRB(xAt(i) - 4, probPts[i].dy, xAt(i) + 4, bot),
            const Radius.circular(3),
          );
          canvas.drawRRect(rect, barPaint);
        }
      }
      final rainCurve = _monotoneSpline(probPts);
      final rainFill = Path.from(rainCurve)
        ..lineTo(xAt(count), bot)
        ..lineTo(xAt(0), bot)
        ..close();
      canvas.drawPath(rainFill, Paint()..color = const Color(0x248AD6FF));
      canvas.drawPath(
        rainCurve,
        Paint()
          ..color = const Color(0xE68AD6FF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.45
          ..strokeCap = StrokeCap.round,
      );
    }

    const warm = Color(0xFFFFBE65);
    const mid = Color(0xFFFFDB95);
    const cold = Color(0xFF8ED7FA);
    final strokeShader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [warm, mid, cold],
    ).createShader(Rect.fromLTRB(0, top, w, bot));

    canvas.drawPath(
      linePath,
      Paint()
        ..shader = strokeShader
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round
        ..colorFilter = const ColorFilter.mode(
          Color(0x17FFFFFF),
          BlendMode.modulate,
        ),
    );
    canvas.drawPath(
      linePath,
      Paint()
        ..shader = strokeShader
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.85
        ..strokeCap = StrokeCap.round,
    );

    final midTemp = (maxT + minT) / 2;
    for (final i in labelIndices) {
      final pt = pts[i];
      if (i == 0) {
        final glowRect = Rect.fromCircle(center: pt, radius: 15);
        canvas.drawCircle(
          pt,
          15,
          Paint()
            ..shader = RadialGradient(
              colors: [warm.withValues(alpha: 0.62), warm.withValues(alpha: 0)],
            ).createShader(glowRect),
        );
        canvas.drawCircle(pt, 5.6, Paint()..color = warm);
        canvas.drawCircle(
          pt,
          5.6,
          Paint()
            ..color = const Color(0xFFFFF8E1)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.3,
        );
      } else {
        canvas.drawCircle(pt, 3.6, Paint()..color = const Color(0xFF1D2B37));
        canvas.drawCircle(
          pt,
          3.6,
          Paint()
            ..color = temps[i] > midTemp ? warm : cold
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }

      _paintCenteredText(
        canvas,
        text: formatTemperature(temps[i]),
        center: Offset(pt.dx, pt.dy - 19),
        style: const TextStyle(
          fontFamily: dialFontFamily,
          color: _inkForeground,
          fontSize: 17.5,
          fontWeight: FontWeight.w700,
          fontFeatures: tabularFigures,
        ),
      );

      final hourLabel = i == 0
          ? 'Now'
          : _formatHour(times[i], use24Hour: use24Hour);
      _paintCenteredText(
        canvas,
        text: hourLabel,
        center: Offset(pt.dx, h - 10),
        style: TextStyle(
          fontFamily: dialFontFamily,
          color: i == 0 ? _inkForeground : _inkMuted,
          fontSize: 14.7,
          fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400,
          fontFeatures: tabularFigures,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HourlySplineChartPainter oldDelegate) =>
      oldDelegate.hours != hours ||
      oldDelegate.fallbackTemp != fallbackTemp ||
      oldDelegate.use24Hour != use24Hour;
}

class _FiveDayStrip extends StatelessWidget {
  final List<DailyForecast> days;
  final double currentTemp;

  const _FiveDayStrip({required this.days, required this.currentTemp});

  @override
  Widget build(BuildContext context) {
    if (days.isEmpty) return const SizedBox.shrink();
    var weekMin = days.first.low;
    var weekMax = days.first.high;
    for (final day in days) {
      if (day.low < weekMin) weekMin = day.low;
      if (day.high > weekMax) weekMax = day.high;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < days.length; i++)
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  i == 0 ? 'Today' : formatShortWeekday(days[i].date),
                  style: TextStyle(
                    fontSize: 18,
                    height: 1.15,
                    fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400,
                    color: _inkForeground,
                  ),
                ),
                const SizedBox(height: 5),
                _WeatherIconArt(icon: days[i].condition.icon, size: 36),
                const SizedBox(height: 5),
                Text(
                  formatTemperature(days[i].high),
                  style: const TextStyle(
                    fontSize: 21,
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                    color: _inkForeground,
                    fontFeatures: tabularFigures,
                  ),
                ),
                const SizedBox(height: 5),
                SizedBox(
                  width: 55,
                  height: 12,
                  child: CustomPaint(
                    painter: _RangeBarPainter(
                      low: days[i].low,
                      high: days[i].high,
                      weekMin: weekMin,
                      weekMax: weekMax,
                      currentTemp: i == 0 ? currentTemp : null,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  formatTemperature(days[i].low),
                  style: const TextStyle(
                    fontSize: 17,
                    height: 1.15,
                    color: _inkMuted,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RangeBarPainter extends CustomPainter {
  final double low;
  final double high;
  final double weekMin;
  final double weekMax;
  final double? currentTemp;

  const _RangeBarPainter({
    required this.low,
    required this.high,
    required this.weekMin,
    required this.weekMax,
    this.currentTemp,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final span = (weekMax - weekMin).abs() < 0.01 ? 1.0 : (weekMax - weekMin);
    final barY = (size.height - 5) / 2;
    final trackRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, barY, size.width, 5),
      const Radius.circular(7),
    );
    canvas.drawRRect(trackRect, Paint()..color = _inkTrack);

    final loFrac = ((low - weekMin) / span).clamp(0.0, 1.0);
    final hiFrac = ((high - weekMin) / span).clamp(loFrac, 1.0);
    final left = loFrac * size.width;
    final right = math
        .max(left + 5, hiFrac * size.width)
        .clamp(0.0, size.width);
    final fillRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(left, barY, right, barY + 5),
      const Radius.circular(7),
    );
    final spectrum = const LinearGradient(
      stops: [0.0, 0.30, 0.64, 1.0],
      colors: [
        Color(0xFF82C7F6),
        Color(0xFFA6D9E5),
        Color(0xFFF5D696),
        Color(0xFFFFAC56),
      ],
    ).createShader(Rect.fromLTWH(0, barY, size.width, 5));
    canvas.drawRRect(fillRect, Paint()..shader = spectrum);

    final nowT = currentTemp;
    if (nowT != null) {
      final dotX = (((nowT - weekMin) / span).clamp(0.0, 1.0)) * size.width;
      final center = Offset(dotX, size.height / 2);
      canvas.drawCircle(center, 7, Paint()..color = const Color(0x55FFE7AB));
      canvas.drawCircle(center, 6, Paint()..color = const Color(0xFF132433));
      canvas.drawCircle(center, 4.5, Paint()..color = _inkForeground);
    }
  }

  @override
  bool shouldRepaint(covariant _RangeBarPainter oldDelegate) =>
      oldDelegate.low != low ||
      oldDelegate.high != high ||
      oldDelegate.weekMin != weekMin ||
      oldDelegate.weekMax != weekMax ||
      oldDelegate.currentTemp != currentTemp;
}

class _WeatherIconArt extends StatelessWidget {
  final WeatherIcon icon;
  final double size;

  const _WeatherIconArt({required this.icon, required this.size});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _WeatherGlyphPainter(icon: icon)),
    );
  }
}

class _WeatherGlyphPainter extends CustomPainter {
  final WeatherIcon icon;

  const _WeatherGlyphPainter({required this.icon});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 80, size.height / 80);
    switch (icon) {
      case WeatherIcon.sun:
        _paintSun(canvas);
      case WeatherIcon.moon:
        _paintMoon(canvas);
      case WeatherIcon.partlyCloudy:
        canvas.save();
        canvas.translate(21, -1);
        canvas.scale(0.73);
        _paintSun(canvas);
        canvas.restore();
        canvas.save();
        canvas.translate(0, 13);
        _paintCloud(canvas);
        canvas.restore();
      case WeatherIcon.cloud:
        _paintBackCloud(canvas);
        canvas.save();
        canvas.translate(0, 5);
        _paintCloud(canvas);
        canvas.restore();
      case WeatherIcon.fog:
        _paintBackCloud(canvas);
        canvas.save();
        canvas.translate(0, -2);
        _paintCloud(canvas);
        canvas.restore();
        final mist = Paint()
          ..color = const Color(0xCCE0EDF7)
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(const Offset(14, 62), const Offset(62, 62), mist);
        canvas.drawLine(const Offset(22, 71), const Offset(54, 71), mist);
      case WeatherIcon.rain:
        _paintBackCloud(canvas);
        canvas.save();
        canvas.translate(0, -4);
        _paintCloud(canvas);
        canvas.restore();
        _paintRainDrops(canvas, includeCenter: true);
      case WeatherIcon.snow:
        _paintBackCloud(canvas);
        canvas.save();
        canvas.translate(0, -4);
        _paintCloud(canvas);
        canvas.restore();
        final flake = Paint()..color = const Color(0xFFE6F5FF);
        for (final offset in const [
          Offset(24, 64),
          Offset(40, 68),
          Offset(56, 64),
          Offset(32, 74),
          Offset(48, 74),
        ]) {
          canvas.drawCircle(offset, 3.2, flake);
        }
      case WeatherIcon.storm:
        _paintBackCloud(canvas);
        canvas.save();
        canvas.translate(0, -4);
        _paintCloud(canvas);
        canvas.restore();
        _paintRainDrops(canvas, includeCenter: false);
        _paintBolt(canvas);
    }
    canvas.restore();
  }

  void _paintSun(Canvas canvas) {
    final glint = Paint()
      ..shader = const RadialGradient(
        colors: [Color(0xA1FFB232), Color(0x00FFBB35)],
      ).createShader(Rect.fromCircle(center: const Offset(40, 40), radius: 42));
    canvas.drawCircle(const Offset(40, 40), 42, glint);

    final ray = Paint()
      ..color = const Color(0xFFFFC354)
      ..strokeWidth = 3.9
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 12; i++) {
      canvas.save();
      canvas.translate(40, 40);
      canvas.rotate(i * math.pi / 6);
      canvas.drawLine(const Offset(0, -35), const Offset(0, -27.5), ray);
      canvas.restore();
    }

    final bodyRect = Rect.fromCircle(
      center: const Offset(40, 40),
      radius: 21.3,
    );
    canvas.drawCircle(
      const Offset(40, 40),
      21.3,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFFAD0), Color(0xFFFFDA66), Color(0xFFF59824)],
        ).createShader(bodyRect),
    );
    canvas.drawCircle(
      const Offset(40, 40),
      21.3,
      Paint()
        ..color = const Color(0xFFFFE4A4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final highlight = Path()
      ..moveTo(24, 37)
      ..arcToPoint(const Offset(39, 24), radius: const Radius.circular(16));
    canvas.drawPath(
      highlight,
      Paint()
        ..color = const Color(0xCCFFFBD1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round,
    );
  }

  void _paintMoon(Canvas canvas) {
    final glint = Paint()
      ..shader = const RadialGradient(
        colors: [Color(0x4AFFB232), Color(0x00FFBB35)],
      ).createShader(Rect.fromCircle(center: const Offset(39, 42), radius: 36));
    canvas.drawCircle(const Offset(39, 42), 36, glint);

    final crescent = Path()
      ..moveTo(44, 8)
      ..arcToPoint(
        const Offset(72, 50),
        radius: const Radius.circular(32),
        largeArc: true,
        clockwise: false,
      )
      ..cubicTo(45, 60, 23, 31, 44, 8)
      ..close();
    canvas.drawPath(
      crescent,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFFAE4), Color(0xFFFFDDA0)],
        ).createShader(const Rect.fromLTWH(10, 8, 64, 64)),
    );

    final starPaint = Paint()..color = const Color(0xFFFFF0BD);
    final bigStar = Path()
      ..moveTo(55, 10)
      ..quadraticBezierTo(56, 21, 65, 22)
      ..quadraticBezierTo(56, 23, 55, 32)
      ..quadraticBezierTo(54, 23, 45, 22)
      ..quadraticBezierTo(54, 21, 55, 10)
      ..close();
    final smallStar = Path()
      ..moveTo(69, 29)
      ..lineTo(71, 34)
      ..lineTo(76, 36)
      ..lineTo(71, 38)
      ..lineTo(69, 43)
      ..lineTo(67, 38)
      ..lineTo(62, 36)
      ..lineTo(67, 34)
      ..close();
    canvas.drawPath(bigStar, starPaint);
    canvas.drawPath(smallStar, starPaint);
  }

  void _paintBackCloud(Canvas canvas) {
    canvas.save();
    canvas.translate(16, -3);
    canvas.scale(0.75);
    _paintCloud(canvas, alpha: 0.8);
    canvas.restore();
  }

  void _paintCloud(Canvas canvas, {double alpha = 1}) {
    final puff = Path()
      ..moveTo(20, 57)
      ..cubicTo(0, 57, 0, 30, 19, 29)
      ..cubicTo(22, 7, 55, 5, 60, 29)
      ..cubicTo(79, 31, 81, 57, 61, 57)
      ..close();
    canvas.drawPath(
      puff,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFFFFFFF).withValues(alpha: alpha),
            const Color(0xFFE0EDF7).withValues(alpha: alpha),
            const Color(0xFF91AED0).withValues(alpha: alpha),
          ],
        ).createShader(const Rect.fromLTWH(0, 8, 80, 50)),
    );
    canvas.drawPath(
      puff,
      Paint()
        ..color = const Color(0xFFD9E9FA).withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );
    final rim = Path()
      ..moveTo(20, 29)
      ..cubicTo(24, 28, 30, 29, 33, 33)
      ..moveTo(48, 36)
      ..quadraticBezierTo(52, 29, 60, 29);
    canvas.drawPath(
      rim,
      Paint()
        ..color = const Color(0xFFF8FDFF).withValues(alpha: 0.72 * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round,
    );
  }

  void _paintRainDrops(Canvas canvas, {required bool includeCenter}) {
    final dropPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFBFEAFF), Color(0xFF63B6F8)],
      ).createShader(const Rect.fromLTWH(16, 58, 48, 20))
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    final xs = includeCenter ? const [24.0, 40.0, 56.0] : const [24.0, 56.0];
    for (var i = 0; i < xs.length; i++) {
      final y = (i.isOdd && includeCenter) ? 64.0 : 60.0;
      canvas.drawLine(Offset(xs[i], y), Offset(xs[i] - 5, y + 10), dropPaint);
    }
  }

  void _paintBolt(Canvas canvas) {
    final bolt = Path()
      ..moveTo(40, 41)
      ..lineTo(27, 61)
      ..lineTo(38, 61)
      ..lineTo(33, 77)
      ..lineTo(55, 53)
      ..lineTo(44, 53)
      ..lineTo(51, 41)
      ..close();
    canvas.drawPath(
      bolt,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFF6A5), Color(0xFFFFAD36)],
        ).createShader(const Rect.fromLTWH(27, 41, 28, 36)),
    );
    canvas.drawPath(
      bolt,
      Paint()
        ..color = const Color(0xFFFFE8AA)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
  }

  @override
  bool shouldRepaint(covariant _WeatherGlyphPainter oldDelegate) =>
      oldDelegate.icon != icon;
}

class _MapPinPainter extends CustomPainter {
  final Color color;

  const _MapPinPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final pin = Path()
      ..moveTo(20, 10)
      ..cubicTo(20, 15.5, 12, 22, 12, 22)
      ..cubicTo(12, 22, 4, 15.5, 4, 10)
      ..arcToPoint(const Offset(20, 10), radius: const Radius.circular(8))
      ..close();
    canvas.drawPath(pin, paint);
    canvas.drawCircle(const Offset(12, 10), 3, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MapPinPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _WaterDropPainter extends CustomPainter {
  final Color color;

  const _WaterDropPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final drop = Path()
      ..moveTo(12, 2)
      ..cubicTo(9, 7, 5, 11, 5, 15)
      ..arcToPoint(
        const Offset(19, 15),
        radius: const Radius.circular(7),
        clockwise: false,
      )
      ..cubicTo(19, 11, 15, 7, 12, 2)
      ..close();
    canvas.drawPath(drop, paint);
    final shine = Path()
      ..moveTo(8.5, 15)
      ..cubicTo(8.5, 16.7, 9.5, 17.8, 10.8, 18.2);
    canvas.drawPath(shine, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _WaterDropPainter oldDelegate) =>
      oldDelegate.color != color;
}

Path _monotoneSpline(List<Offset> pts) {
  final path = Path()..moveTo(pts.first.dx, pts.first.dy);
  double slope(int j) {
    if (j <= 0 || j >= pts.length - 1) return 0;
    final dxL = pts[j].dx - pts[j - 1].dx;
    final dxR = pts[j + 1].dx - pts[j].dx;
    if (dxL.abs() < 1e-6 || dxR.abs() < 1e-6) return 0;
    final l = (pts[j].dy - pts[j - 1].dy) / dxL;
    final r = (pts[j + 1].dy - pts[j].dy) / dxR;
    if (l * r <= 0) return 0;
    return 2 * r * l / (l + r);
  }

  for (var i = 0; i < pts.length - 1; i++) {
    final p0 = pts[i];
    final p1 = pts[i + 1];
    final dx = (p1.dx - p0.dx) / 3;
    path.cubicTo(
      p0.dx + dx,
      p0.dy + dx * slope(i),
      p1.dx - dx,
      p1.dy - dx * slope(i + 1),
      p1.dx,
      p1.dy,
    );
  }
  return path;
}

void _drawDashedPath(
  Canvas canvas,
  Path source,
  Paint paint, {
  required double dash,
  required double gap,
}) {
  for (final metric in source.computeMetrics()) {
    var distance = 0.0;
    while (distance < metric.length) {
      final end = math.min(distance + dash, metric.length);
      canvas.drawPath(metric.extractPath(distance, end), paint);
      distance += dash + gap;
    }
  }
}

void _paintCenteredText(
  Canvas canvas, {
  required String text,
  required Offset center,
  required TextStyle style,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  painter.paint(
    canvas,
    Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
  );
  painter.dispose();
}
