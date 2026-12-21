import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/ambient_photo_frame_view.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';
import 'package:reaprime/src/tablet_ui/weather_atmosphere_layer.dart';
import 'package:reaprime/src/tablet_ui/weather_cinema_ribbon_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/mock_settings_service.dart';

const _seattle = WeatherLocation(
  name: 'Seattle',
  admin1: 'WA',
  country: 'United States',
  latitude: 47.61,
  longitude: -122.33,
);

WeatherSnapshot _snapshot({
  DateTime? fetchedAt,
  WeatherLocation location = _seattle,
  WeatherUnit unit = WeatherUnit.fahrenheit,
  double temperature = 64,
  double feelsLike = 63,
  int weatherCode = 0,
  bool isDay = true,
  int humidityPercent = 52,
  double windSpeed = 5,
  List<HourlyForecast>? hourlyForecast,
  List<DailyForecast>? dailyForecast,
}) {
  final base = fetchedAt ?? DateTime(2026, 6, 9, 7, 42);
  return WeatherSnapshot(
    fetchedAt: base,
    location: location,
    unit: unit,
    temperature: temperature,
    feelsLike: feelsLike,
    weatherCode: weatherCode,
    isDay: isDay,
    humidityPercent: humidityPercent,
    windSpeed: windSpeed,
    hourlyForecast:
        hourlyForecast ??
        [
          for (var i = 0; i < 16; i++)
            HourlyForecast(
              time: DateTime(base.year, base.month, base.day, base.hour + i),
              temperature: 64.0 + (i <= 8 ? i * 1.75 : (16 - i) * 1.2),
              weatherCode: 0,
              precipitationProbability: 0,
            ),
        ],
    dailyForecast:
        dailyForecast ??
        [
          for (var d = 0; d < 5; d++)
            DailyForecast(
              date: DateTime(base.year, base.month, base.day + d),
              high: [78.0, 74.0, 66.0, 68.0, 75.0][d],
              low: [54.0, 55.0, 51.0, 49.0, 52.0][d],
              weatherCode: [0, 2, 61, 2, 0][d],
              sunrise: DateTime(base.year, base.month, base.day + d, 5, 11),
              sunset: DateTime(base.year, base.month, base.day + d, 21, 5),
            ),
        ],
  );
}

Map<String, dynamic> _forecastJson() => {
  'current': {
    'time': '2026-06-09T07:42',
    'temperature_2m': 64.0,
    'apparent_temperature': 63.0,
    'weather_code': 0,
    'wind_speed_10m': 5.0,
    'relative_humidity_2m': 52,
    'is_day': 1,
  },
  'hourly': {
    'time': [
      for (var h = 0; h < 36; h++)
        DateTime(2026, 6, 9, h).toIso8601String().substring(0, 16),
    ],
    'temperature_2m': [for (var h = 0; h < 36; h++) 60.0 + (h % 14)],
    'weather_code': [for (var h = 0; h < 36; h++) 0],
    'precipitation_probability': [for (var h = 0; h < 36; h++) 0],
  },
  'daily': {
    'time': [
      '2026-06-09',
      '2026-06-10',
      '2026-06-11',
      '2026-06-12',
      '2026-06-13',
    ],
    'temperature_2m_max': [78.0, 74.0, 66.0, 68.0, 75.0],
    'temperature_2m_min': [54.0, 55.0, 51.0, 49.0, 52.0],
    'weather_code': [0, 2, 61, 2, 0],
    'sunrise': [
      for (var d = 9; d < 14; d++)
        '2026-06-${d.toString().padLeft(2, '0')}T05:11',
    ],
    'sunset': [
      for (var d = 9; d < 14; d++)
        '2026-06-${d.toString().padLeft(2, '0')}T21:05',
    ],
  },
};

void main() {
  group('WeatherArtMood', () {
    test('maps weather codes and day/night to the four bundled art moods', () {
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 0, isDay: true)),
        WeatherArtMood.sunny,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 2, isDay: true)),
        WeatherArtMood.sunny,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 0, isDay: false)),
        WeatherArtMood.night,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 2, isDay: false)),
        WeatherArtMood.night,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 3, isDay: true)),
        WeatherArtMood.rain,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 61, isDay: true)),
        WeatherArtMood.rain,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 73, isDay: false)),
        WeatherArtMood.rain,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 95, isDay: true)),
        WeatherArtMood.storm,
      );
      expect(
        WeatherArtMood.fromSnapshot(_snapshot(weatherCode: 99, isDay: false)),
        WeatherArtMood.storm,
      );
    });

    test('dry cloudy nights use the night art behind the night animation', () {
      for (final code in const [3, 45, 48]) {
        final snapshot = _snapshot(weatherCode: code, isDay: false);
        expect(WeatherArtMood.fromSnapshot(snapshot), WeatherArtMood.night);
        expect(
          WeatherAtmosphereMood.fromSnapshot(snapshot),
          WeatherAtmosphereMood.clearNight,
        );
      }
    });
  });

  group('WeatherAtmosphereMood', () {
    void expectMood(
      WeatherAtmosphereMood mood,
      List<int> codes, {
      required bool isDay,
    }) {
      for (final code in codes) {
        expect(
          WeatherAtmosphereMood.fromSnapshot(
            _snapshot(weatherCode: code, isDay: isDay),
          ),
          mood,
          reason: 'code $code, isDay $isDay',
        );
      }
    }

    test('maps dry daytime weather to sun or drifting clouds', () {
      expectMood(WeatherAtmosphereMood.sunny, [0, 1], isDay: true);
      expectMood(WeatherAtmosphereMood.partlyCloudy, [
        2,
        3,
        45,
        48,
      ], isDay: true);
    });

    test('maps dry nighttime weather to the night sky', () {
      expectMood(WeatherAtmosphereMood.clearNight, [
        0,
        1,
        2,
        3,
        45,
        48,
      ], isDay: false);
    });

    test('keeps rain, heavy rain and storms animated day and night', () {
      for (final isDay in const [true, false]) {
        expectMood(WeatherAtmosphereMood.rain, [
          51,
          53,
          55,
          56,
          57,
          61,
          63,
          71,
          80,
        ], isDay: isDay);
        expectMood(WeatherAtmosphereMood.heavyRain, [
          65,
          66,
          67,
          81,
          82,
        ], isDay: isDay);
        expectMood(WeatherAtmosphereMood.storm, [95, 96, 99], isDay: isDay);
      }
    });
  });

  group('WeatherAtmosphereScene', () {
    const expectedSpriteCounts = {
      WeatherAtmosphereMood.sunny: 101,
      WeatherAtmosphereMood.partlyCloudy: 62,
      WeatherAtmosphereMood.rain: 136,
      WeatherAtmosphereMood.heavyRain: 147,
      WeatherAtmosphereMood.storm: 140,
      WeatherAtmosphereMood.clearNight: 119,
    };
    const thirdDropletSprite = {
      WeatherAtmosphereMood.rain: 135,
      WeatherAtmosphereMood.heavyRain: 143,
      WeatherAtmosphereMood.storm: 139,
    };

    for (final mood in WeatherAtmosphereMood.values) {
      test('${mood.name} animates reused buffers within the sprite budget', () {
        final scene = WeatherAtmosphereScene(mood);
        addTearDown(scene.dispose);
        final transforms = scene.transforms;
        final colors = scene.colors;
        final rects = scene.spriteRects;
        final firstFrame = transforms.toList();
        final dropletIndex = thirdDropletSprite[mood];
        int dropletCenterYMillis() {
          final i = dropletIndex!;
          return ((transforms[4 * i + 3] + 18 * transforms[4 * i]) * 1000)
              .round();
        }

        final dropletY = <int>[
          if (dropletIndex != null) dropletCenterYMillis(),
        ];

        expect(scene.spriteCount, expectedSpriteCounts[mood]);
        expect(
          scene.spriteCount,
          lessThanOrEqualTo(weatherAtmosphereSpriteBudget),
        );
        for (var frame = 0; frame < 1800; frame++) {
          scene.advance(1 / 15);
          if (dropletIndex != null && (frame == 0 || frame == 1799)) {
            dropletY.add(dropletCenterYMillis());
          }
          for (var i = 0; i < transforms.length; i += 4) {
            final determinant =
                transforms[i] * transforms[i] +
                transforms[i + 1] * transforms[i + 1];
            if (!(determinant > 1e-8) ||
                !transforms[i + 2].isFinite ||
                !transforms[i + 3].isFinite) {
              fail('sprite ${i ~/ 4} cannot be drawn at ${scene.seconds}s');
            }
          }
        }
        if (dropletIndex != null) {
          expect(dropletY, [95978, 97468, 305501]);
        }
        expect(transforms.toList(), isNot(firstFrame));
        expect(scene.transforms, same(transforms));
        expect(scene.colors, same(colors));
        expect(scene.spriteRects, same(rects));
      });

      test('${mood.name} paints with one clipped atlas batch', () {
        final resources = WeatherAtmosphereResources();
        addTearDown(resources.dispose);
        final scene = WeatherAtmosphereScene(mood);
        addTearDown(scene.dispose);
        final canvas = TestRecordingCanvas();

        WeatherAtmospherePainter(
          scene: scene,
          atlas: resources.atlas,
        ).paint(canvas, const Size(962, 385));

        expect(canvas.invocations.map((call) => call.invocation.memberName), [
          #clipRect,
          #drawRawAtlas,
        ]);
      });
    }

    test('lightning flickers twice per strike and stays dark between', () {
      final scene = WeatherAtmosphereScene(WeatherAtmosphereMood.storm);
      addTearDown(scene.dispose);
      const strikeCentiseconds = [320, 1700, 3100, 4750, 6000, 7800, 9500];
      final expectedFlashStarts = [
        for (final strike in strikeCentiseconds) ...[strike, strike + 17],
      ];
      final flashStarts = <int>[];
      var previous = 0;
      var rising = false;
      for (var cs = 0; cs < 11200; cs++) {
        scene.seek(cs / 100);
        final glow = scene.colors.first >>> 24 & 0xFF;
        final insideStrike = strikeCentiseconds.any(
          (strike) => cs >= strike && cs <= strike + 120,
        );
        if (!insideStrike) {
          expect(glow, 0, reason: 'expected dark sky at ${cs / 100}s');
        }
        if (glow > previous + 8 && !rising) flashStarts.add(cs);
        rising = glow > previous;
        previous = glow;
      }
      expect(flashStarts, expectedFlashStarts);
    });
  });

  group('buildWeatherStory', () {
    test('describes sunny warming day', () {
      final now = DateTime(2026, 6, 9, 7, 42);
      final story = buildWeatherStory(_snapshot(), now);
      expect(story.lead, 'Clear through sunset');
      expect(story.highlight, '+14° by 3 PM');
    });

    test('describes dry period before incoming rain', () {
      final now = DateTime(2026, 6, 9, 12, 18);
      final rainSnap = _snapshot(
        fetchedAt: now,
        temperature: 58,
        feelsLike: 55,
        weatherCode: 3,
        hourlyForecast: [
          for (var i = 0; i < 13; i++)
            HourlyForecast(
              time: DateTime(2026, 6, 9, 12 + i),
              temperature: 58.0 - i * 0.5,
              weatherCode: i >= 4 ? 61 : 3,
              precipitationProbability: i >= 4 ? (i == 4 ? 75 : 60) : 0,
            ),
        ],
      );
      final story = buildWeatherStory(rainSnap, now);
      expect(story.lead, 'Dry until 4 PM');
      expect(story.highlight, '75% chance of rain');
    });

    test('describes clear night with overnight low', () {
      final now = DateTime(2026, 6, 9, 21, 16);
      final nightSnap = _snapshot(
        fetchedAt: now,
        temperature: 52,
        feelsLike: 50,
        weatherCode: 0,
        isDay: false,
        hourlyForecast: [
          for (var i = 0; i < 13; i++)
            HourlyForecast(
              time: DateTime(2026, 6, 9, 21 + i),
              temperature: [
                52.0,
                51.0,
                50.0,
                49.0,
                48.0,
                47.0,
                46.0,
                46.0,
                46.0,
                48.0,
                51.0,
                54.0,
                57.0,
              ][i],
              weatherCode: 0,
              precipitationProbability: 0,
            ),
        ],
      );
      final story = buildWeatherStory(nightSnap, now);
      expect(story.lead, 'Cool, clear night');
      expect(story.highlight, 'Low of 46°');
    });

    test('describes thunderstorm peak and winds', () {
      final now = DateTime(2026, 6, 9, 16, 32);
      final stormSnap = _snapshot(
        fetchedAt: now,
        temperature: 71,
        feelsLike: 74,
        weatherCode: 95,
        windSpeed: 18,
        hourlyForecast: [
          for (var i = 0; i < 13; i++)
            HourlyForecast(
              time: DateTime(2026, 6, 9, 16 + i),
              temperature: 71.0 - i,
              weatherCode: i <= 4 ? 95 : 61,
              precipitationProbability: [
                65,
                80,
                95,
                95,
                90,
                65,
                35,
                20,
                15,
                10,
                5,
                5,
                0,
              ][i],
            ),
        ],
      );
      final story = buildWeatherStory(stormSnap, now);
      expect(story.lead, 'Storms peak 6–8 PM');
      expect(story.highlight, '18 mph winds');
    });

    test('handles empty hourly and daily forecasts without throwing', () {
      final now = DateTime(2026, 6, 9, 9, 0);
      final sparse = _snapshot(
        hourlyForecast: const [],
        dailyForecast: const [],
      );
      final story = buildWeatherStory(sparse, now);
      expect(story.lead, 'Clear now');
      expect(story.highlight, 'Feels like 63°');
    });
  });

  group('WeatherCinemaRibbonView', () {
    void expectCompositorOnly(WidgetTester tester) {
      final root = find.byKey(const Key('weather-cinema-ribbon'));
      Finder within(Type type) =>
          find.descendant(of: root, matching: find.byType(type));
      expect(within(BackdropFilter), findsNothing);
      expect(within(ShaderMask), findsNothing);
      expect(within(Opacity), findsNothing);
      expect(tester.takeException(), isNull);
    }

    testWidgets('renders full Cinema Ribbon layout cleanly at tablet size', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(962, 601);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: WeatherCinemaRibbonView(
            snapshot: _snapshot(),
            readiness: const MachineReadiness(
              MachineReadinessKind.sleeping,
              'Sleeping',
            ),
            now: DateTime(2026, 6, 9, 7, 42),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('weather-cinema-ribbon')), findsOneWidget);
      expect(find.text('7:42'), findsOneWidget);
      expect(find.text('AM'), findsOneWidget);
      expect(find.text('Tuesday, June 9'), findsOneWidget);
      expect(find.text('64°'), findsOneWidget);
      expect(find.text('Clear'), findsOneWidget);
      expect(find.text('Feels like 63°'), findsOneWidget);
      expect(find.text('Seattle, WA'), findsOneWidget);
      expect(find.text('Sleeping'), findsOneWidget);
      expect(find.text('NEXT 12 HOURS'), findsOneWidget);
      expect(find.text('5-DAY FORECAST'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      expectCompositorOnly(tester);
    });

    testWidgets('respects 24-hour clock and stays overflow-free on long text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(480, 360);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final extreme = _snapshot(
        location: const WeatherLocation(
          name: 'Llanfairpwllgwyngyllgogerychwyrndrobwllllantysiliogogogoch',
          admin1: 'Anglesey',
          country: 'United Kingdom',
          latitude: 53.22,
          longitude: -4.2,
        ),
        weatherCode: 99,
        unit: WeatherUnit.celsius,
        temperature: 22,
        feelsLike: 24,
        windSpeed: 31,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(480, 360),
              alwaysUse24HourFormat: true,
            ),
            child: WeatherCinemaRibbonView(
              snapshot: extreme,
              readiness: const MachineReadiness(
                MachineReadinessKind.ready,
                'Ready · 93°C',
              ),
              now: DateTime(2026, 6, 9, 16, 32),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('16:32'), findsOneWidget);
      expect(find.text('PM'), findsNothing);
      expectCompositorOnly(tester);
    });
  });

  group('readiness pill placement', () {
    for (final label in const [
      'Sleeping',
      'Refill the water tank to continue',
    ]) {
      testWidgets('"$label" sits bottom right above the dock, clear of the '
          'headline', (tester) async {
        tester.view.physicalSize = const Size(962, 601);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final snapshot = _snapshot();
        final now = DateTime(2026, 6, 9, 7, 42);
        await tester.pumpWidget(
          MaterialApp(
            home: WeatherCinemaRibbonView(
              snapshot: snapshot,
              readiness: MachineReadiness(
                MachineReadinessKind.refillWater,
                label,
              ),
              now: now,
            ),
          ),
        );

        final pill = tester.getRect(find.byKey(const Key('ambient-readiness')));
        final headline = tester.getRect(
          find.textContaining(
            buildWeatherStory(snapshot, now).lead,
            findRichText: true,
          ),
        );
        expect(pill.right, 925);
        expect(pill.height, 31);
        expect(headline.top, 327);
        expect(pill.left - headline.right, 20);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  group('weather atmosphere rendering', () {
    const ready = MachineReadiness(MachineReadinessKind.ready, 'Ready');
    const moodCodes = {
      WeatherAtmosphereMood.sunny: (0, true),
      WeatherAtmosphereMood.partlyCloudy: (3, true),
      WeatherAtmosphereMood.rain: (61, true),
      WeatherAtmosphereMood.heavyRain: (82, true),
      WeatherAtmosphereMood.storm: (95, true),
      WeatherAtmosphereMood.clearNight: (0, false),
    };

    Widget ribbon(WeatherAtmosphereMood mood) {
      final (code, isDay) = moodCodes[mood]!;
      return WeatherCinemaRibbonView(
        snapshot: _snapshot(weatherCode: code, isDay: isDay),
        readiness: ready,
        now: DateTime(2026, 6, 9, 7, 42),
      );
    }

    void useTabletSurface(WidgetTester tester) {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1280 / 962;
      addTearDown(tester.view.reset);
    }

    WeatherAtmosphereScene sceneIn(WidgetTester tester, [Finder? scope]) {
      final layer = find.byType(WeatherAtmosphereLayer);
      final paint = find.descendant(
        of: scope == null ? layer : find.descendant(of: scope, matching: layer),
        matching: find.byType(CustomPaint),
      );
      return (tester.widget<CustomPaint>(paint).painter!
              as WeatherAtmospherePainter)
          .scene;
    }

    Finder slideLayer(String prefix) => find.byWidgetPredicate(
      (widget) =>
          widget is RepaintBoundary &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(prefix),
    );

    for (final mood in WeatherAtmosphereMood.values) {
      testWidgets('${mood.name} advances frames without rebuilds or repaints '
          'of the static layers', (tester) async {
        useTabletSurface(tester);
        await tester.pumpWidget(MaterialApp(home: ribbon(mood)));
        await tester.pump(const Duration(seconds: 1));
        final scene = sceneIn(tester);
        expect(scene.mood, mood);

        int paintCount(String key) {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(Key(key)),
          );
          return boundary.debugAsymmetricPaintCount +
              boundary.debugSymmetricPaintCount;
        }

        final backdropPaints = paintCount('weather-backdrop-layer');
        final foregroundPaints = paintCount('weather-foreground-layer');
        final atmospherePaints = paintCount('weather-atmosphere-layer');
        final startSeconds = scene.seconds;
        final rebuilt = <Element>[];
        debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element);
        try {
          for (var frame = 0; frame < 30; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        } finally {
          debugOnRebuildDirtyWidget = null;
        }

        expect(rebuilt, isEmpty);
        expect(paintCount('weather-backdrop-layer'), backdropPaints);
        expect(paintCount('weather-foreground-layer'), foregroundPaints);
        expect(
          paintCount('weather-atmosphere-layer'),
          atmospherePaints + (mood.movesSlowly ? 15 : 30),
        );
        expect(((scene.seconds - startSeconds) * 1e6).round(), 480000);

        final root = find.byKey(const Key('weather-cinema-ribbon'));
        for (final type in const [Opacity, BackdropFilter, ShaderMask]) {
          expect(
            find.descendant(of: root, matching: find.byType(type)),
            findsNothing,
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        expect(tester.binding.transientCallbackCount, 0);
      });
    }

    test('only soft drifting moods run at the reduced frame rate', () {
      expect(WeatherAtmosphereMood.values.where((mood) => mood.movesSlowly), [
        WeatherAtmosphereMood.sunny,
        WeatherAtmosphereMood.partlyCloudy,
        WeatherAtmosphereMood.clearNight,
      ]);
    });

    testWidgets('slow moods request no frames while they rest', (tester) async {
      useTabletSurface(tester);
      await tester.pumpWidget(
        MaterialApp(home: ribbon(WeatherAtmosphereMood.clearNight)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.binding.delayed(const Duration(milliseconds: 24));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.binding.delayed(const Duration(milliseconds: 1));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('swaps animation when weather changes on the same slide', (
      tester,
    ) async {
      useTabletSurface(tester);
      await tester.pumpWidget(
        MaterialApp(home: ribbon(WeatherAtmosphereMood.partlyCloudy)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        MaterialApp(home: ribbon(WeatherAtmosphereMood.heavyRain)),
      );
      final scene = sceneIn(tester);
      expect(scene.mood, WeatherAtmosphereMood.heavyRain);
      final seconds = scene.seconds;
      await tester.pump(const Duration(milliseconds: 50));
      expect(((scene.seconds - seconds) * 1e6).round(), 50000);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('disabled animations hold a static first frame', (
      tester,
    ) async {
      useTabletSurface(tester);
      Widget app({required bool disabled}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(962, 601),
            disableAnimations: disabled,
          ),
          child: ribbon(WeatherAtmosphereMood.storm),
        ),
      );

      await tester.pumpWidget(app(disabled: true));
      await tester.pump(const Duration(seconds: 4));
      final scene = sceneIn(tester);
      expect(scene.seconds, 0);
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(app(disabled: false));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect((scene.seconds * 1e6).round(), 32000);

      await tester.pumpWidget(app(disabled: true));
      await tester.pump(const Duration(milliseconds: 16));
      expect(scene.seconds, 0);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a disabled TickerMode pauses and resumes without a jump', (
      tester,
    ) async {
      useTabletSurface(tester);
      Widget app({required bool enabled}) => MaterialApp(
        home: TickerMode(
          enabled: enabled,
          child: ribbon(WeatherAtmosphereMood.rain),
        ),
      );
      await tester.pumpWidget(app(enabled: true));
      await tester.pump(const Duration(milliseconds: 50));
      final scene = sceneIn(tester);
      await tester.pumpWidget(app(enabled: false));
      final paused = scene.seconds;
      await tester.pump(const Duration(seconds: 20));
      expect(scene.seconds, paused);

      await tester.pumpWidget(app(enabled: true));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(((scene.seconds - paused) * 1e6).round(), 116000);
      await tester.pumpWidget(const SizedBox());
    });

    for (final transition in PhotoFrameTransition.values) {
      testWidgets('${transition.label} freezes the outgoing weather in place '
          'while the incoming slide animates', (tester) async {
        useTabletSurface(tester);
        Future<void> pumpSlide(String key, Widget child) => tester.pumpWidget(
          MaterialApp(
            home: PhotoFrameTransitionStage(
              transition: transition,
              displayDuration: const Duration(seconds: 10),
              allowDrift: !key.startsWith('weather'),
              slideKey: key,
              child: child,
            ),
          ),
        );
        const photo = ColoredBox(color: Colors.black);

        await pumpSlide('photo-a', photo);
        await pumpSlide('weather-storm', ribbon(WeatherAtmosphereMood.storm));
        await tester.pump(const Duration(milliseconds: 60));
        final scene = sceneIn(tester, slideLayer('photo-frame-in-weather-'));
        final entering = scene.seconds;
        await tester.pump(const Duration(milliseconds: 60));
        expect(((scene.seconds - entering) * 1e6).round(), 60000);
        await tester.pump(const Duration(seconds: 2));

        await pumpSlide('photo-b', photo);
        final outgoing = slideLayer('photo-frame-out-weather-');
        expect(outgoing, findsOneWidget);
        expect(sceneIn(tester, outgoing), same(scene));
        final layer = tester.element(
          find.descendant(
            of: outgoing,
            matching: find.byType(WeatherAtmosphereLayer),
          ),
        );
        expect(TickerMode.valuesOf(layer).enabled, isFalse);
        final frozenAt = scene.seconds;
        expect((frozenAt * 1e6).round(), 220000);
        for (var frame = 0; frame < 10; frame++) {
          await tester.pump(const Duration(milliseconds: 40));
          expect(scene.seconds, frozenAt);
        }

        await tester.pump(const Duration(seconds: 2));
        expect(find.byType(WeatherAtmosphereLayer), findsNothing);
        await tester.pumpWidget(const SizedBox());
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      });
    }

    for (final transition in PhotoFrameTransition.values) {
      testWidgets(
        '${transition.label} flattens the entering weather and starts '
        'it once it lands',
        (tester) async {
          useTabletSurface(tester);
          Future<void> pumpSlide(
            String key,
            Widget child, {
            required bool hold,
          }) => tester.pumpWidget(
            MaterialApp(
              home: PhotoFrameTransitionStage(
                transition: transition,
                displayDuration: const Duration(seconds: 10),
                allowDrift: !hold,
                holdWhileEntering: hold,
                slideKey: key,
                child: child,
              ),
            ),
          );
          bool isFlattened(String prefix) => tester
              .widget<SnapshotWidget>(
                find.descendant(
                  of: slideLayer(prefix),
                  matching: find.byType(SnapshotWidget),
                ),
              )
              .controller
              .allowSnapshotting;
          const photo = ColoredBox(color: Colors.black);

          await pumpSlide('photo-a', photo, hold: false);
          expect(isFlattened('photo-frame-in-photo-'), isFalse);

          await pumpSlide(
            'weather-rain',
            ribbon(WeatherAtmosphereMood.rain),
            hold: true,
          );
          final scene = sceneIn(tester);
          for (var frame = 0; frame < 10; frame++) {
            await tester.pump(const Duration(milliseconds: 40));
            expect(scene.seconds, 0);
            expect(isFlattened('photo-frame-in-weather-'), isTrue);
            expect(isFlattened('photo-frame-out-photo-'), isTrue);
          }

          await tester.pump(const Duration(seconds: 2));
          await tester.pump(const Duration(milliseconds: 40));
          await tester.pump(const Duration(milliseconds: 40));
          expect(sceneIn(tester), same(scene));
          expect(isFlattened('photo-frame-in-weather-'), isFalse);
          expect((scene.seconds * 1e6).round(), 140000);

          await pumpSlide('photo-b', photo, hold: false);
          await tester.pump(const Duration(milliseconds: 40));
          expect(isFlattened('photo-frame-out-weather-'), isTrue);
          expect(isFlattened('photo-frame-in-photo-'), isFalse);

          await tester.pumpWidget(const SizedBox());
          expect(tester.binding.transientCallbackCount, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('shared resources outlive the slide and resume its clock', (
      tester,
    ) async {
      useTabletSurface(tester);
      final resources = WeatherAtmosphereResources();
      addTearDown(resources.dispose);
      Widget app() => MaterialApp(
        home: WeatherCinemaRibbonView(
          snapshot: _snapshot(),
          readiness: ready,
          now: DateTime(2026, 6, 9, 7, 42),
          atmosphere: resources,
        ),
      );
      await tester.pumpWidget(app());
      await tester.pump(const Duration(milliseconds: 80));
      final seconds = sceneIn(tester).seconds;
      expect((seconds * 1e6).round(), 80000);

      await tester.pumpWidget(const SizedBox());
      expect(resources.atlas.debugDisposed, isFalse);
      await tester.pumpWidget(app());
      expect(sceneIn(tester).seconds, seconds);
      await tester.pumpWidget(const SizedBox());
      expect(tester.binding.transientCallbackCount, 0);
    });
  });

  group('AmbientPhotoFrameView weather cycling', () {
    late WeatherService weather;
    late GooglePhotosPickerService photos;
    late Directory photosCache;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      weather = WeatherService(
        preferences: prefs,
        client: MockClient(
          (_) async => http.Response(jsonEncode(_forecastJson()), 200),
        ),
        clock: () => DateTime(2026, 6, 9, 7, 42),
      );
      await weather.initialize();
      await weather.setLocation(_seattle);

      photosCache = await Directory.systemTemp.createTemp(
        'weather_cycle_photos',
      );
      photos = GooglePhotosPickerService(
        preferences: prefs,
        cacheRoot: photosCache,
        client: MockClient((_) async => http.Response('{}', 200)),
        autoPoll: false,
        autoAdvance: true,
      );
      await photos.initialize();
    });

    tearDown(() async {
      weather.dispose();
      photos.dispose();
      if (await photosCache.exists()) {
        await photosCache.delete(recursive: true);
      }
    });

    Future<void> importPhotos(WidgetTester tester, int count) async {
      await tester.runAsync(() async {
        final source = await Directory.systemTemp.createTemp('cycle_src');
        addTearDown(() => source.delete(recursive: true));
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
        );
        final files = <File>[];
        for (var i = 0; i < count; i++) {
          final file = File('${source.path}/photo-$i.png');
          await file.writeAsBytes([...png, i]);
          files.add(file);
        }
        expect(await photos.importLocalFiles(files), count);
      });
    }

    testWidgets(
      'interleaves Cinema Ribbon weather slide between photos and wakes on tap',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await importPhotos(tester, 4);
        await photos.setSlideIntervalSeconds(10);
        var woke = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: AmbientPhotoFrameView(
              photosService: photos,
              weatherService: weather,
              readiness: const MachineReadiness(
                MachineReadinessKind.sleeping,
                'Sleeping',
              ),
              now: DateTime(2026, 6, 9, 7, 42),
              onWake: () => woke++,
              intervalSeconds: 10,
              transition: PhotoFrameTransition.crossfade,
              weatherEnabled: true,
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('ambient-hud')), findsOneWidget);
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsNothing);

        await tester.pump(const Duration(seconds: 10));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsOneWidget);
        expect(find.byKey(const Key('ambient-hud')), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('ambient-photo-frame')),
            matching: find.byType(Opacity),
          ),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('weather-cinema-ribbon')));
        expect(woke, 1);

        await tester.pump(const Duration(seconds: 10));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsNothing);
        expect(find.byKey(const Key('ambient-hud')), findsOneWidget);

        photos.togglePause();
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'tapping weather badge on a photo transitions to Cinema Ribbon for 1 minute without waking',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await importPhotos(tester, 4);
        await photos.setSlideIntervalSeconds(10);
        var woke = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: AmbientPhotoFrameView(
              photosService: photos,
              weatherService: weather,
              readiness: const MachineReadiness(
                MachineReadinessKind.sleeping,
                'Sleeping',
              ),
              now: DateTime(2026, 6, 9, 7, 42),
              onWake: () => woke++,
              intervalSeconds: 10,
              transition: PhotoFrameTransition.smoothSlide,
              weatherEnabled: true,
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsNothing);
        expect(find.byKey(const Key('ambient-weather')), findsOneWidget);

        Finder layer(String prefix) => find.byWidgetPredicate(
          (widget) =>
              widget is RepaintBoundary &&
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(prefix),
        );

        await tester.tap(find.byKey(const Key('ambient-weather')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(woke, 0);
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsOneWidget);

        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('ambient-hud')), findsNothing);

        await tester.pump(const Duration(milliseconds: 58749));
        expect(layer('photo-frame-in-weather-'), findsOneWidget);
        expect(layer('photo-frame-out-weather-'), findsNothing);
        expect(find.byKey(const Key('ambient-hud')), findsNothing);

        await tester.pump(const Duration(milliseconds: 1));
        expect(layer('photo-frame-in-photo-'), findsOneWidget);
        expect(layer('photo-frame-out-weather-'), findsOneWidget);

        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsNothing);
        expect(find.byKey(const Key('ambient-hud')), findsOneWidget);

        await tester.pump(const Duration(seconds: 10));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsOneWidget);
        expect(woke, 0);

        photos.togglePause();
        await tester.pumpWidget(const SizedBox());
      },
    );

    for (final decoded in const [true, false]) {
      testWidgets(
        decoded
            ? 'flattens the entering weather once its art is decoded'
            : 'keeps the entering weather live while its art still decodes',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          imageCache.clear();
          imageCache.clearLiveImages();
          await importPhotos(tester, 4);

          await tester.pumpWidget(
            MaterialApp(
              home: AmbientPhotoFrameView(
                photosService: photos,
                weatherService: weather,
                readiness: const MachineReadiness(
                  MachineReadinessKind.sleeping,
                  'Sleeping',
                ),
                now: DateTime(2026, 6, 9, 7, 42),
                onWake: () {},
                transition: PhotoFrameTransition.crossfade,
                weatherEnabled: true,
              ),
            ),
          );
          if (decoded) {
            final context = tester.element(find.byType(AmbientPhotoFrameView));
            await tester.runAsync(() async {
              for (final provider in [
                weatherArtImageProvider(WeatherArtMood.sunny),
                weatherArtTintImageProvider(WeatherArtMood.sunny),
              ]) {
                await precacheImage(provider, context);
              }
            });
            await tester.pump();
          }

          await tester.tap(find.byKey(const Key('ambient-weather')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final entering = tester.widget<SnapshotWidget>(
            find.ancestor(
              of: find.byKey(const Key('weather-cinema-ribbon')),
              matching: find.byType(SnapshotWidget),
            ),
          );
          expect(entering.controller.allowSnapshotting, decoded);

          photos.togglePause();
          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    testWidgets(
      'stays on Cinema Ribbon when weather is enabled without photos',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            home: AmbientPhotoFrameView(
              photosService: photos,
              weatherService: weather,
              readiness: const MachineReadiness(
                MachineReadinessKind.ready,
                'Ready',
              ),
              now: DateTime(2026, 6, 9, 7, 42),
              onWake: () {},
              intervalSeconds: 10,
              weatherEnabled: true,
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('weather-cinema-ribbon')), findsOneWidget);
        expect(find.byKey(const Key('ambient-hud')), findsNothing);

        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(seconds: 10));
          await tester.pump(const Duration(seconds: 1));
          expect(
            find.byKey(const Key('weather-cinema-ribbon')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('ambient-hud')), findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('disabled weather toggle never switches to weather slide', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: AmbientPhotoFrameView(
            photosService: null,
            weatherService: weather,
            readiness: const MachineReadiness(
              MachineReadinessKind.ready,
              'Ready',
            ),
            now: DateTime(2026, 6, 9, 7, 42),
            onWake: () {},
            intervalSeconds: 10,
            weatherEnabled: false,
          ),
        ),
      );
      await tester.pump();

      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 10));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('weather-cinema-ribbon')), findsNothing);
        expect(find.byKey(const Key('ambient-hud')), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Screensaver settings tab toggles Enable weather', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final settings = SettingsController(MockSettingsService());
      await settings.loadSettings();
      final de1 = MockDe1Controller(controller: DeviceController([]));
      final scale = MockScaleController();
      final workflow = WorkflowController();

      await tester.pumpWidget(
        MaterialApp(
          home: TabletShellView(
            settingsController: settings,
            de1Controller: de1,
            scaleController: scale,
            workflowController: workflow,
            weatherService: weather,
            photosService: photos,
            clock: () => DateTime(2026, 6, 9, 7, 42),
            idleTimeout: null,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-screensaver')));
      await tester.pump();

      expect(settings.photoFrameWeatherEnabled, isTrue);
      final toggle = find.byKey(const Key('photo-weather-enabled'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();
      expect(settings.photoFrameWeatherEnabled, isFalse);

      await tester.tap(toggle);
      await tester.pump();
      expect(settings.photoFrameWeatherEnabled, isTrue);

      await tester.pumpWidget(const SizedBox());
    });

    for (final transition in PhotoFrameTransition.values) {
      testWidgets(
        '${transition.label} animates cleanly between photo and Cinema Ribbon',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);

          await importPhotos(tester, 4);
          await photos.setSlideIntervalSeconds(10);

          Finder layer(String prefix) => find.byWidgetPredicate(
            (widget) =>
                widget is RepaintBoundary &&
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(prefix),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: AmbientPhotoFrameView(
                photosService: photos,
                weatherService: weather,
                readiness: const MachineReadiness(
                  MachineReadinessKind.sleeping,
                  'Sleeping',
                ),
                now: DateTime(2026, 6, 9, 7, 42),
                onWake: () {},
                intervalSeconds: 10,
                transition: transition,
                fit: BoxFit.contain,
                weatherEnabled: true,
              ),
            ),
          );
          await tester.pump();
          expect(layer('photo-frame-in-photo-'), findsOneWidget);

          await tester.pump(const Duration(seconds: 10));
          await tester.pump(const Duration(milliseconds: 250));
          expect(layer('photo-frame-out-photo-'), findsOneWidget);
          expect(layer('photo-frame-in-weather-'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('ambient-photo-frame')),
              matching: find.byType(Opacity),
            ),
            findsNothing,
          );

          await tester.pump(const Duration(milliseconds: 1400));
          expect(layer('photo-frame-out-'), findsNothing);
          expect(layer('photo-frame-in-weather-'), findsOneWidget);
          expect(find.byKey(const Key('ambient-hud')), findsNothing);

          await tester.pump(const Duration(seconds: 9));
          await tester.pump(const Duration(milliseconds: 250));
          expect(layer('photo-frame-out-weather-'), findsOneWidget);
          expect(layer('photo-frame-in-photo-'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('ambient-photo-frame')),
              matching: find.byType(Opacity),
            ),
            findsNothing,
          );

          await tester.pump(const Duration(milliseconds: 1400));
          expect(layer('photo-frame-out-'), findsNothing);
          expect(layer('photo-frame-in-photo-'), findsOneWidget);
          expect(find.byKey(const Key('ambient-hud')), findsOneWidget);

          photos.togglePause();
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });
}
