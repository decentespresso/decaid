import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _portland = WeatherLocation(
  name: 'Portland',
  admin1: 'Oregon',
  country: 'United States',
  latitude: 45.52,
  longitude: -122.68,
);

Map<String, dynamic> _forecastJson({double temperature = 48.2, int code = 2}) =>
    {
      'current': {
        'time': '2026-12-20T09:15',
        'temperature_2m': temperature,
        'apparent_temperature': 44.0,
        'weather_code': code,
        'wind_speed_10m': 7.4,
        'relative_humidity_2m': 81,
        'is_day': 1,
      },
      'hourly': {
        'time': [
          for (var h = 0; h < 48; h++)
            DateTime(2026, 12, 20, h).toIso8601String().substring(0, 16),
        ],
        'temperature_2m': [for (var h = 0; h < 48; h++) 40.0 + h],
        'weather_code': [for (var h = 0; h < 48; h++) h.isEven ? 61 : 3],
        'precipitation_probability': [for (var h = 0; h < 48; h++) h],
      },
      'daily': {
        'time': [
          '2026-12-20',
          '2026-12-21',
          '2026-12-22',
          '2026-12-23',
          '2026-12-24',
        ],
        'temperature_2m_max': [50.1, 52.0, 47.3, 45.0, 44.2],
        'temperature_2m_min': [39.0, 41.2, 38.8, 35.5, 33.0],
        'weather_code': [2, 61, 63, 71, 95],
        'sunrise': [
          '2026-12-20T07:49',
          '2026-12-21T07:50',
          '2026-12-22T07:50',
          '2026-12-23T07:51',
          '2026-12-24T07:51',
        ],
        'sunset': [
          '2026-12-20T16:29',
          '2026-12-21T16:30',
          '2026-12-22T16:30',
          '2026-12-23T16:31',
          '2026-12-24T16:32',
        ],
      },
    };

class _OpenMeteoStub {
  final List<Uri> requests = [];
  int forecastStatus = 200;
  double temperature = 48.2;
  int geoJsStatus = 404;
  Map<String, dynamic> geoJsBody = const {};
  int ipWhoIsStatus = 404;
  Map<String, dynamic> ipWhoIsBody = const {};
  String? forecastDateHeader;
  int? utcOffsetSeconds;
  String? forecastTimezone;

  int get geoCalls => requests
      .where((uri) => uri.host == 'get.geojs.io' || uri.host == 'ipwho.is')
      .length;

  int get forecastCalls =>
      requests.where((uri) => uri.path == '/v1/forecast').length;

  MockClient client() => MockClient((request) async {
    requests.add(request.url);
    if (request.url.host == 'get.geojs.io') {
      return http.Response(jsonEncode(geoJsBody), geoJsStatus);
    }
    if (request.url.host == 'ipwho.is') {
      return http.Response(jsonEncode(ipWhoIsBody), ipWhoIsStatus);
    }
    if (request.url.host == WeatherService.geocodingHost) {
      return http.Response(
        jsonEncode({
          'results': [
            {
              'name': 'Portland',
              'admin1': 'Oregon',
              'country': 'United States',
              'latitude': 45.52,
              'longitude': -122.68,
            },
            {
              'name': 'Portland',
              'admin1': 'Maine',
              'country': 'United States',
              'latitude': 43.66,
              'longitude': -70.26,
            },
            {'name': 'Broken'},
          ],
        }),
        200,
      );
    }
    if (forecastStatus != 200) return http.Response('oops', forecastStatus);
    return http.Response(
      jsonEncode({
        ..._forecastJson(temperature: temperature),
        'utc_offset_seconds': ?utcOffsetSeconds,
        'timezone': ?forecastTimezone,
      }),
      200,
      headers: {'date': ?forecastDateHeader},
    );
  });
}

void main() {
  late _OpenMeteoStub stub;
  final now = DateTime(2026, 12, 20, 9, 20);

  setUp(() {
    stub = _OpenMeteoStub();
    SharedPreferences.setMockInitialValues({});
  });

  Future<WeatherService> build({
    Map<String, Object>? prefs,
    DateTime Function()? clock,
  }) async {
    if (prefs != null) SharedPreferences.setMockInitialValues(prefs);
    final preferences = await SharedPreferences.getInstance();
    return WeatherService(
      preferences: preferences,
      client: stub.client(),
      clock: clock ?? () => now,
    );
  }

  WeatherSnapshot cachedSnapshot(DateTime fetchedAt) => parseForecast(
    _forecastJson(temperature: 30),
    location: _portland,
    unit: WeatherUnit.fahrenheit,
    fetchedAt: fetchedAt,
  );

  Map<String, Object> cachedPrefs(DateTime fetchedAt) => {
    weatherLocationPrefKey: jsonEncode(_portland.toJson()),
    weatherSnapshotPrefKey: jsonEncode(cachedSnapshot(fetchedAt).toJson()),
  };

  group('WeatherCondition', () {
    test('maps WMO codes to labels and icon keys', () {
      final cases = <(int, bool, String, String)>[
        (0, true, 'Clear', 'sun'),
        (0, false, 'Clear', 'moon'),
        (2, true, 'Partly cloudy', 'partly_cloudy'),
        (3, true, 'Overcast', 'cloud'),
        (45, true, 'Fog', 'fog'),
        (61, true, 'Light rain', 'rain'),
        (63, true, 'Rain', 'rain'),
        (73, true, 'Snow', 'snow'),
        (95, true, 'Thunderstorm', 'storm'),
        (99, true, 'Thunderstorm with hail', 'storm'),
        (12345, true, 'Unknown', 'cloud'),
      ];
      for (final (code, isDay, label, icon) in cases) {
        final condition = WeatherCondition.fromCode(code, isDay: isDay);
        expect(condition.label, label, reason: 'code $code');
        expect(condition.iconKey, icon, reason: 'code $code');
      }
    });
  });

  group('WeatherService', () {
    test(
      'defaults to fahrenheit and fetches nothing when location is unknown',
      () async {
        final service = await build();
        addTearDown(service.dispose);
        await service.initialize();
        await service.refresh();
        expect(service.unit, WeatherUnit.fahrenheit);
        expect(service.location, isNull);
        expect(service.snapshot, isNull);
        expect(service.lastError, isNull);
        expect(stub.geoCalls, 2);
        expect(stub.forecastCalls, 0);
      },
    );

    test('searchLocations queries Open-Meteo geocoding', () async {
      final service = await build();
      addTearDown(service.dispose);
      final results = await service.searchLocations('  Portland ');
      final uri = stub.requests.single;
      expect(uri.host, 'geocoding-api.open-meteo.com');
      expect(uri.path, '/v1/search');
      expect(uri.queryParameters, {
        'name': 'Portland',
        'count': '6',
        'language': 'en',
        'format': 'json',
      });
      expect(results, hasLength(2));
      expect(results.first, _portland);
      expect(results.last.displayName, 'Portland, Maine, United States');
      expect(await service.searchLocations('   '), isEmpty);
    });

    test('setLocation fetches, parses and persists the forecast', () async {
      final service = await build();
      addTearDown(service.dispose);
      await service.initialize();
      await service.setLocation(_portland);

      expect(stub.forecastCalls, 1);
      final uri = stub.requests.last;
      expect(uri.host, 'api.open-meteo.com');
      expect(uri.path, '/v1/forecast');
      expect(uri.queryParameters['latitude'], '45.52');
      expect(uri.queryParameters['longitude'], '-122.68');
      expect(
        uri.queryParameters['current'],
        'temperature_2m,apparent_temperature,weather_code,wind_speed_10m,'
        'relative_humidity_2m,is_day',
      );
      expect(
        uri.queryParameters['hourly'],
        'temperature_2m,weather_code,precipitation_probability',
      );
      expect(
        uri.queryParameters['daily'],
        'temperature_2m_max,temperature_2m_min,weather_code,sunrise,sunset',
      );
      expect(uri.queryParameters['temperature_unit'], 'fahrenheit');
      expect(uri.queryParameters['wind_speed_unit'], 'mph');
      expect(uri.queryParameters['forecast_days'], '5');
      expect(uri.queryParameters['timezone'], 'auto');

      final snapshot = service.snapshot!;
      expect(snapshot.location, _portland);
      expect(snapshot.fetchedAt, now);
      expect(snapshot.temperature, 48.2);
      expect(snapshot.feelsLike, 44.0);
      expect(snapshot.conditionLabel, 'Partly cloudy');
      expect(snapshot.iconKey, 'partly_cloudy');
      expect(snapshot.isDay, isTrue);
      expect(snapshot.humidityPercent, 81);
      expect(snapshot.windSpeed, 7.4);
      expect(snapshot.hourlyForecast, hasLength(weatherHourlyForecastHours));
      expect(snapshot.hourlyForecast.first.time, DateTime(2026, 12, 20, 9));
      expect(snapshot.hourlyForecast.first.precipitationProbability, 9);
      expect(snapshot.dailyForecast, hasLength(5));
      expect(snapshot.dailyForecast[1].condition.label, 'Light rain');
      expect(snapshot.dailyForecast.last.high, 44.2);
      expect(
        snapshot.dailyForecast.first.sunset,
        DateTime(2026, 12, 20, 16, 29),
      );
      expect(service.lastError, isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString(weatherLocationPrefKey)!),
        _portland.toJson(),
      );
      final stored = WeatherSnapshot.fromJson(
        jsonDecode(prefs.getString(weatherSnapshotPrefKey)!)
            as Map<String, dynamic>,
      );
      expect(stored.temperature, 48.2);
      expect(stored.dailyForecast, hasLength(5));
    });

    test(
      'renders a fresh cached snapshot at startup without fetching',
      () async {
        final service = await build(
          prefs: cachedPrefs(now.subtract(const Duration(minutes: 5))),
        );
        addTearDown(service.dispose);
        await service.initialize();
        expect(service.snapshot!.temperature, 30);
        expect(service.location, _portland);
        expect(stub.requests, isEmpty);
      },
    );

    test(
      'shows stale cache immediately and refreshes in the background',
      () async {
        final service = await build(
          prefs: cachedPrefs(now.subtract(const Duration(hours: 2))),
        );
        addTearDown(service.dispose);
        await service.initialize();
        expect(service.snapshot!.temperature, 30);
        expect(service.isRefreshing, isTrue);
        await service.refresh();
        expect(stub.forecastCalls, 1);
        expect(service.snapshot!.temperature, 48.2);
        expect(service.isRefreshing, isFalse);
      },
    );

    test('setUnit persists the unit and refetches in celsius', () async {
      final service = await build(
        prefs: cachedPrefs(now.subtract(const Duration(minutes: 1))),
      );
      addTearDown(service.dispose);
      await service.initialize();
      await service.setUnit(WeatherUnit.celsius);
      final uri = stub.requests.single;
      expect(uri.queryParameters['temperature_unit'], 'celsius');
      expect(uri.queryParameters['wind_speed_unit'], 'kmh');
      expect(service.snapshot!.unit, WeatherUnit.celsius);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(weatherUnitPrefKey), 'celsius');
    });

    test('keeps the cached snapshot and records an error on failure', () async {
      stub.forecastStatus = 503;
      final service = await build(
        prefs: cachedPrefs(now.subtract(const Duration(hours: 1))),
      );
      addTearDown(service.dispose);
      await service.initialize();
      await service.refresh();
      expect(service.snapshot!.temperature, 30);
      expect(service.lastError, contains('503'));
    });

    test(
      'network errors never expose the request URL or coordinates',
      () async {
        SharedPreferences.setMockInitialValues(
          cachedPrefs(now.subtract(const Duration(hours: 1))),
        );
        final service = WeatherService(
          preferences: await SharedPreferences.getInstance(),
          client: MockClient(
            (request) async =>
                throw http.ClientException('Connection refused', request.url),
          ),
          clock: () => now,
        );
        addTearDown(service.dispose);
        await service.initialize();
        await service.refresh();
        expect(service.lastError, 'Weather service unreachable');
        expect(service.lastError, isNot(contains('latitude')));
        expect(service.lastError, isNot(contains('45.52')));
      },
    );

    test('describeWeatherError maps failures to safe messages', () {
      expect(
        describeWeatherError(const WeatherException('HTTP 503')),
        'HTTP 503',
      );
      expect(
        describeWeatherError(TimeoutException('slow')),
        'Weather request timed out',
      );
      expect(
        describeWeatherError(const FormatException('bad')),
        'Unreadable weather response',
      );
      expect(
        describeWeatherError(StateError('https://x?latitude=1')),
        'Weather refresh failed',
      );
    });

    test('ignores an unreadable cached snapshot', () async {
      final service = await build(
        prefs: {
          weatherLocationPrefKey: jsonEncode(_portland.toJson()),
          weatherSnapshotPrefKey: '{"broken": true}',
        },
      );
      addTearDown(service.dispose);
      await service.initialize();
      await service.refresh();
      expect(service.snapshot!.temperature, 48.2);
    });

    test('refreshes every 15 minutes until disposed', () async {
      final preferences = await (() async {
        SharedPreferences.setMockInitialValues(
          cachedPrefs(now.subtract(const Duration(minutes: 1))),
        );
        return SharedPreferences.getInstance();
      })();
      fakeAsync((async) {
        var clock = now;
        final service = WeatherService(
          preferences: preferences,
          client: stub.client(),
          clock: () => clock,
        );
        var notifications = 0;
        service.addListener(() => notifications++);
        service.initialize();
        async.flushMicrotasks();
        expect(stub.forecastCalls, 0);

        stub.temperature = 55;
        clock = clock.add(const Duration(minutes: 15));
        async.elapse(const Duration(minutes: 15));
        expect(stub.forecastCalls, 1);
        expect(service.snapshot!.temperature, 55);
        expect(notifications, greaterThan(1));

        async.elapse(const Duration(minutes: 15));
        expect(stub.forecastCalls, 2);

        service.dispose();
        async.elapse(const Duration(hours: 1));
        expect(stub.forecastCalls, 2);
        expect(async.pendingTimers, isEmpty);
      });
    });

    group('IP location detection', () {
      const geoJsPortland = {
        'latitude': '45.5234',
        'longitude': '-122.6762',
        'city': 'Portland',
        'region': 'Oregon',
        'country': 'United States',
        'timezone': 'America/Los_Angeles',
      };

      test('reads string coordinates from geojs', () async {
        stub
          ..geoJsStatus = 200
          ..geoJsBody = geoJsPortland;
        final service = await build();
        addTearDown(service.dispose);
        final location = await service.detectLocationFromIp();
        expect(
          stub.requests.single.toString(),
          geoJsLocationEndpoint.toString(),
        );
        expect(location!.name, 'Portland');
        expect(location.admin1, 'Oregon');
        expect(location.country, 'United States');
        expect(location.latitude, 45.5234);
        expect(location.longitude, -122.6762);
        expect(service.timezone, 'America/Los_Angeles');
      });

      test('falls back to ipwho.is when geojs fails', () async {
        stub
          ..geoJsStatus = 500
          ..ipWhoIsStatus = 200
          ..ipWhoIsBody = {
            'success': true,
            'latitude': 52.52,
            'longitude': 13.405,
            'city': 'Berlin',
            'region': 'Land Berlin',
            'country': 'Germany',
            'timezone': {'id': 'Europe/Berlin', 'offset': 3600},
          };
        final service = await build();
        addTearDown(service.dispose);
        final location = await service.detectLocationFromIp();
        expect(stub.requests.map((uri) => uri.host), [
          'get.geojs.io',
          'ipwho.is',
        ]);
        expect(location!.displayName, 'Berlin, Land Berlin, Germany');
        expect(location.latitude, 52.52);
        expect(service.timezone, 'Europe/Berlin');
      });

      test('returns null when every provider fails or is unusable', () async {
        stub
          ..geoJsStatus = 200
          ..geoJsBody = {'city': 'Nowhere'}
          ..ipWhoIsStatus = 200
          ..ipWhoIsBody = {'success': false, 'message': 'Reserved range'};
        final service = await build();
        addTearDown(service.dispose);
        expect(await service.detectLocationFromIp(), isNull);

        final offline = WeatherService(
          preferences: await SharedPreferences.getInstance(),
          client: MockClient(
            (request) async =>
                throw http.ClientException('offline', request.url),
          ),
          clock: () => now,
        );
        addTearDown(offline.dispose);
        expect(await offline.detectLocationFromIp(), isNull);
        expect(await offline.useCurrentLocation(), isFalse);
        expect(offline.lastError, 'Could not detect your location');
      });

      test('first launch detects, saves and fetches immediately', () async {
        stub
          ..geoJsStatus = 200
          ..geoJsBody = geoJsPortland;
        final service = await build();
        addTearDown(service.dispose);
        await service.initialize();

        expect(service.location!.name, 'Portland');
        expect(stub.forecastCalls, 1);
        expect(service.snapshot!.temperature, 48.2);
        final prefs = await SharedPreferences.getInstance();
        final saved = WeatherLocation.fromJson(
          jsonDecode(prefs.getString(weatherLocationPrefKey)!)
              as Map<String, dynamic>,
        );
        expect(saved, service.location);
      });

      test('a saved location is never replaced by detection', () async {
        stub
          ..geoJsStatus = 200
          ..geoJsBody = geoJsPortland;
        final service = await build(
          prefs: cachedPrefs(now.subtract(const Duration(minutes: 5))),
        );
        addTearDown(service.dispose);
        await service.initialize();
        expect(service.location, _portland);
        expect(stub.geoCalls, 0);
      });

      test('useCurrentLocation switches to the detected place', () async {
        stub
          ..geoJsStatus = 200
          ..geoJsBody = geoJsPortland;
        final service = await build(
          prefs: cachedPrefs(now.subtract(const Duration(minutes: 5))),
        );
        addTearDown(service.dispose);
        await service.initialize();
        expect(await service.useCurrentLocation(), isTrue);
        expect(service.location!.latitude, 45.5234);
        expect(stub.forecastCalls, 1);
        expect(service.isDetectingLocation, isFalse);
      });
    });

    group('internet clock', () {
      final deviceUtc = DateTime.utc(2026, 12, 20, 17, 20);

      test('falls back to the device clock before any sync', () async {
        final service = await build(clock: () => deviceUtc);
        addTearDown(service.dispose);
        expect(service.hasInternetTime, isFalse);
        expect(service.currentLocalTime(), deviceUtc);
      });

      test(
        'applies Date header skew and location offset over a wrong device zone',
        () async {
          stub
            ..forecastDateHeader = HttpDate.format(
              deviceUtc.add(const Duration(minutes: 2)),
            )
            ..utcOffsetSeconds = -28800
            ..forecastTimezone = 'America/Los_Angeles';
          final service = await build(clock: () => deviceUtc);
          addTearDown(service.dispose);
          await service.setLocation(_portland);

          expect(service.hasInternetTime, isTrue);
          expect(service.clockSkew, const Duration(minutes: 2));
          expect(service.utcOffsetSeconds, -28800);
          expect(service.timezone, 'America/Los_Angeles');
          final local = service.currentLocalTime();
          expect(local.isUtc, isFalse);
          expect(
            [local.year, local.month, local.day, local.hour, local.minute],
            [2026, 12, 20, 9, 22],
          );
        },
      );

      test('a half-hour offset crosses midnight correctly', () async {
        stub
          ..forecastDateHeader = HttpDate.format(DateTime.utc(2026, 12, 20, 19))
          ..utcOffsetSeconds = 19800;
        final service = await build(
          clock: () => DateTime.utc(2026, 12, 20, 19),
        );
        addTearDown(service.dispose);
        await service.setLocation(_portland);
        final local = service.currentLocalTime();
        expect([local.day, local.hour, local.minute], [21, 0, 30]);
      });

      test('skew without an offset keeps the device time zone', () async {
        stub.forecastDateHeader = HttpDate.format(
          now.toUtc().subtract(const Duration(seconds: 90)),
        );
        final service = await build();
        addTearDown(service.dispose);
        await service.setLocation(_portland);
        expect(service.utcOffsetSeconds, isNull);
        expect(service.clockSkew, const Duration(seconds: -90));
        expect(
          service.currentLocalTime(),
          now.subtract(const Duration(seconds: 90)),
        );
      });

      test('an unreadable Date header is ignored', () async {
        stub.forecastDateHeader = 'not a date';
        final service = await build();
        addTearDown(service.dispose);
        await service.setLocation(_portland);
        expect(service.clockSkew, isNull);
        expect(service.snapshot, isNotNull);
        expect(service.currentLocalTime(), now);
      });
    });

    test(
      'mcpSummary exposes current conditions and the daily forecast',
      () async {
        final service = await build();
        addTearDown(service.dispose);
        expect(service.mcpSummary(), isNull);
        await service.setLocation(_portland);
        final summary = service.mcpSummary()!;
        expect(summary['location'], 'Portland, Oregon, United States');
        expect(summary['conditionLabel'], 'Partly cloudy');
        expect(summary['windSpeedUnit'], 'mph');
        expect(summary['forecast'], hasLength(5));
        expect((summary['forecast'] as List).first['date'], '2026-12-20');
      },
    );
  });
}
